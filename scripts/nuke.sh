#!/usr/bin/env bash
# OWNER ONLY. Remove everything: the app stack, then every object version in the state bucket,
# then the bootstrap stack (SPEC §7). Asks for the project name first and stops at the first error.
#   NUKE_DRY_RUN=1  only show what would be deleted.
set -euo pipefail

PROJECT="${PROJECT_NAME:-fastapi-ecs-fargate}"
TF="${TF:-terraform}"
BOOTSTRAP=infra/bootstrap
APP=infra/app
cd "$(git rev-parse --show-toplevel)"

bucket="$($TF -chdir=$BOOTSTRAP output -raw state_bucket)"
region="$(aws s3api get-bucket-location --bucket "$bucket" --query 'LocationConstraint' --output text)"
[[ "$region" == "None" || -z "$region" ]] && region=us-east-1

count_versions() {
  aws s3api list-object-versions --region "$region" --bucket "$bucket" \
    --query '[length(Versions || `[]`), length(DeleteMarkers || `[]`)]' --output text
}

echo "== make nuke: project $PROJECT"
echo "  1. destroy infra/app ($($TF -chdir=$APP state list 2>/dev/null | wc -l | tr -d ' ') resources in state)"
echo "  2. delete every version and delete marker in the state bucket (versions, markers: $(count_versions | tr '\t' ' '))"
echo "  3. destroy infra/bootstrap ($($TF -chdir=$BOOTSTRAP state list | wc -l | tr -d ' ') resources): state bucket, CI roles,"
echo "     OIDC provider, permissions boundary, Cloudflare token secrets, budget"
echo "  Afterwards CI can't reach AWS until you bootstrap again."

if [[ "${NUKE_DRY_RUN:-0}" == "1" ]]; then
  echo "Dry run: nothing deleted."; exit 0
fi

read -r -p "Type the project name ($PROJECT) to continue: " answer
[[ "$answer" == "$PROJECT" ]] || { echo "Aborted."; exit 1; }

echo; echo "== 1/3 destroy infra/app"
make destroy
# Never empty the bucket while app resources are still tracked in its state: they'd be orphaned.
left="$($TF -chdir=$APP state list 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$left" != "0" ]]; then
  echo "infra/app state still lists $left resources; stopping before touching the state bucket." >&2
  exit 1
fi

echo; echo "== 2/3 empty the versioned state bucket"
batch="$(mktemp)"
trap 'rm -f "$batch"' EXIT
while :; do
  aws s3api list-object-versions --region "$region" --bucket "$bucket" --max-items 500 --output json \
    | python3 -I -c '
import json, sys
raw = sys.stdin.read().strip()
d = json.loads(raw) if raw else {}  # the CLI prints nothing at all once the bucket is empty
objs = [{"Key": o["Key"], "VersionId": o["VersionId"]}
        for o in (d.get("Versions") or []) + (d.get("DeleteMarkers") or [])]
json.dump({"Objects": objs, "Quiet": True}, sys.stdout)' >"$batch"
  n="$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["Objects"]))' "$batch")"
  [[ "$n" == "0" ]] && break
  aws s3api delete-objects --region "$region" --bucket "$bucket" --delete "file://$batch" >/dev/null
  echo "  deleted $n"
done
echo "  bucket is empty"

echo; echo "== 3/3 destroy infra/bootstrap"
$TF -chdir=$BOOTSTRAP destroy -input=false

cat <<EOF

Done. Notes:
- The Cloudflare token secrets are scheduled for deletion (recovery window, 7 days by default). To
  bootstrap again sooner, set secret_recovery_days = 0 or force-delete them first.
- Repo variables (role ARNs, TF_STATE_BUCKET) now point at deleted resources; CI fails until re-bootstrap.
- Cloudflare DNS records were removed with the app stack; the zone and its SSL setting are untouched.
EOF
