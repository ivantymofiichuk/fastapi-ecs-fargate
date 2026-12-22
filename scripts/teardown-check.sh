#!/usr/bin/env bash
# Read-only: list what still exists for this project after `make destroy`.
# Expected afterwards: only bootstrap (state bucket, Cloudflare secrets, budget, CI roles, OIDC
# provider, permissions boundary). Exit 0 = no app leftovers, 1 = leftovers, 2 = a check errored.
# It never assumes a "not found" from an error it doesn't recognise, so expired credentials or
# AccessDenied show up as ERROR instead of a false "clean".
set -uo pipefail

PROJECT="${PROJECT_NAME:-fastapi-ecs-fargate}"
REGION="${AWS_REGION:-$(aws configure get region 2>/dev/null || true)}"
REGION="${REGION:-us-east-1}"

LEFTOVER=0
ERRORS=0
mask() { sed -E 's/[0-9]{12}/<acct>/g'; }
say() { printf '  %-9s %s\n' "$1" "$2" | mask; }

# run_check <label> <not-found-regex> <command...>
# Prints LEFTOVER when the command lists something, OK when it lists nothing or AWS says not found.
run_check() {
  local label="$1" notfound="$2"; shift 2
  local out err rc
  err="$(mktemp)"
  out="$("$@" 2>"$err")"; rc=$?
  if [[ $rc -ne 0 ]]; then
    if [[ -n "$notfound" ]] && grep -qE "$notfound" "$err"; then
      say OK "$label: none"
    else
      say ERROR "$label: $(tr '\n' ' ' <"$err" | cut -c1-200)"
      ERRORS=1
    fi
  elif [[ -z "${out//[[:space:]]/}" || "$out" == "None" ]]; then
    say OK "$label: none"
  else
    say LEFTOVER "$label: $(tr '\t\n' '  ' <<<"$out")"
    LEFTOVER=1
  fi
  rm -f "$err"
}

echo "== teardown check: project $PROJECT, region $REGION"
echo
echo "-- app stack (all should be none)"
run_check "load balancer" 'LoadBalancerNotFound' \
  aws elbv2 describe-load-balancers --region "$REGION" --names "$PROJECT" --query 'LoadBalancers[].LoadBalancerName' --output text
run_check "target group" 'TargetGroupNotFound' \
  aws elbv2 describe-target-groups --region "$REGION" --names "$PROJECT" --query 'TargetGroups[].TargetGroupName' --output text
run_check "ECS cluster (active)" '' \
  aws ecs describe-clusters --region "$REGION" --clusters "$PROJECT" --query 'clusters[?status==`ACTIVE`].clusterName' --output text
run_check "ECR repository" 'RepositoryNotFoundException' \
  aws ecr describe-repositories --region "$REGION" --repository-names "$PROJECT" --query 'repositories[].repositoryName' --output text
run_check "log group /ecs/$PROJECT" '' \
  aws logs describe-log-groups --region "$REGION" --log-group-name-prefix "/ecs/$PROJECT" --query 'logGroups[].logGroupName' --output text
run_check "VPC (Project tag)" '' \
  aws ec2 describe-vpcs --region "$REGION" --filters "Name=tag:Project,Values=$PROJECT" --query 'Vpcs[].VpcId' --output text
run_check "Elastic IPs (Project tag)" '' \
  aws ec2 describe-addresses --region "$REGION" --filters "Name=tag:Project,Values=$PROJECT" --query 'Addresses[].PublicIp' --output text
run_check "app IAM roles (/$PROJECT/app/)" '' \
  aws iam list-roles --path-prefix "/$PROJECT/app/" --query 'Roles[].RoleName' --output text

# ENIs only matter if the VPC survived (Fargate ENIs normally vanish with the task).
vpc="$(aws ec2 describe-vpcs --region "$REGION" --filters "Name=tag:Project,Values=$PROJECT" --query 'Vpcs[0].VpcId' --output text 2>/dev/null || true)"
if [[ -n "$vpc" && "$vpc" != "None" ]]; then
  run_check "network interfaces in $vpc" '' \
    aws ec2 describe-network-interfaces --region "$REGION" --filters "Name=vpc-id,Values=$vpc" --query 'NetworkInterfaces[].NetworkInterfaceId' --output text
fi

# The tagging API keeps listing deleted or inactive resources for a while (minutes for EC2, longer
# for ECS), so check each non-bootstrap ARN directly. Prints "gone" (stale entry), "inactive"
# (exists but costs nothing) or "live".
verify_arn() {
  local arn="$1" id="${1##*/}" out
  case "$arn" in
    *":security-group/"*)
      out="$(aws ec2 describe-security-groups --region "$REGION" --group-ids "$id" --query 'SecurityGroups[].GroupId' --output text 2>&1)" \
        || { grep -q 'NotFound' <<<"$out" && echo gone && return; echo "error: $out"; return; }
      echo live ;;
    *":security-group-rule/"*)
      out="$(aws ec2 describe-security-group-rules --region "$REGION" --security-group-rule-ids "$id" --query 'SecurityGroupRules[].SecurityGroupRuleId' --output text 2>&1)" \
        || { grep -q 'NotFound' <<<"$out" && echo gone && return; echo "error: $out"; return; }
      echo live ;;
    *":ecs:"*":cluster/"*)
      out="$(aws ecs describe-clusters --region "$REGION" --clusters "$arn" --query 'clusters[0].status' --output text 2>&1)" || { echo "error: $out"; return; }
      [[ "$out" == "ACTIVE" ]] && echo live || echo inactive ;;
    *":ecs:"*":service/"*)
      local cluster="${arn%/*}"; cluster="${cluster##*/}"
      out="$(aws ecs describe-services --region "$REGION" --cluster "$cluster" --services "$arn" --query 'services[0].status' --output text 2>&1)" || { echo "error: $out"; return; }
      [[ "$out" == "ACTIVE" || "$out" == "DRAINING" ]] && echo live || echo inactive ;;
    *":ecs:"*":task/"*)
      local cluster="${arn%/*}"; cluster="${cluster##*/}"
      out="$(aws ecs describe-tasks --region "$REGION" --cluster "$cluster" --tasks "$arn" --query 'tasks[0].lastStatus' --output text 2>&1)" || { echo "error: $out"; return; }
      [[ "$out" == "STOPPED" || "$out" == "None" ]] && echo inactive || echo live ;;
    *":ecs:"*":task-definition/"*)
      out="$(aws ecs describe-task-definition --region "$REGION" --task-definition "$arn" --query 'taskDefinition.status' --output text 2>&1)" || { echo "error: $out"; return; }
      [[ "$out" == "ACTIVE" ]] && echo live || echo inactive ;;
    *) echo live ;;
  esac
}

echo
echo "-- everything still tagged Project=$PROJECT (Resource Groups Tagging API, regional)"
tagged_err="$(mktemp)"
if tagged="$(aws resourcegroupstaggingapi get-resources --region "$REGION" \
      --tag-filters "Key=Project,Values=$PROJECT" --query 'ResourceTagMappingList[].ResourceARN' \
      --output text 2>"$tagged_err")"; then
  for arn in $tagged; do
    case "$arn" in
      "arn:aws:s3:::$PROJECT-tfstate-"*|*":secret:$PROJECT/cloudflare/"*|*":budget/$PROJECT-"*|*":iam::"*)
        say bootstrap "$arn" ;;
      *)
        state="$(verify_arn "$arn")"
        case "$state" in
          gone)     say stale "$arn (already deleted; tagging API cache)" ;;
          inactive) say inactive "$arn (no cost)" ;;
          error*)   say ERROR "$arn: ${state#error: }"; ERRORS=1 ;;
          *)        say LEFTOVER "$arn"; LEFTOVER=1 ;;
        esac ;;
    esac
  done
  [[ -z "$tagged" ]] && say OK "nothing tagged"
else
  say ERROR "tagging API: $(tr '\n' ' ' <"$tagged_err" | cut -c1-200)"; ERRORS=1
fi
rm -f "$tagged_err"

echo
if [[ $ERRORS -ne 0 ]]; then
  echo "RESULT: some checks errored (credentials? permissions?); not a clean result"; exit 2
elif [[ $LEFTOVER -ne 0 ]]; then
  echo "RESULT: app resources are still there (re-run in a minute if a destroy just finished)"; exit 1
else
  echo "RESULT: no app resources left; only bootstrap remains (~\$0.85/month: 2 secrets + S3)"
fi
