#!/usr/bin/env bash
# Automated half of /tf-review. Never touches AWS: no init with a backend, no plan, no apply.
#
# Usage: check.sh [--all] [--base <ref>]
#   --base <ref>  compare against this ref to find changed stacks (default: origin/main)
#   --all         check every stack under infra/, changed or not
#
# Runs terraform and trivy from local binaries if present, else from pinned Docker images.
# Exit code: 0 if every check passed, 1 if any failed.
set -uo pipefail

TF_VERSION="1.17.3"
TRIVY_VERSION="0.77.0"
BASE="origin/main"
ALL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --all) ALL=1 ;;
    --base) BASE="$2"; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

ROOT="$(git rev-parse --show-toplevel)" || exit 2
cd "$ROOT" || exit 2
CACHE="${TMPDIR:-/tmp}/tf-review-cache"
mkdir -p "$CACHE/tf-plugins" "$CACHE/trivy"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

tf() {
  if command -v terraform >/dev/null; then
    TF_PLUGIN_CACHE_DIR="$CACHE/tf-plugins" terraform "$@"
  else
    docker run --rm -v "$ROOT:/repo" -w /repo -v "$CACHE/tf-plugins:/plugins" \
      -e TF_PLUGIN_CACHE_DIR=/plugins "hashicorp/terraform:$TF_VERSION" "$@"
  fi
}

# trivy <dir> <extra args...>: <dir> is a path relative to the repo or an absolute path in $WORK.
trivy_config() {
  local dir="$1"; shift
  if command -v trivy >/dev/null; then
    trivy config --cache-dir "$CACHE/trivy" --skip-dirs '**/.terraform' -q "$@" "$dir"
  else
    local mount target
    if [[ "$dir" == /* ]]; then mount="$dir"; target=/src; else mount="$ROOT/$dir"; target=/src; fi
    docker run --rm -v "$CACHE/trivy:/root/.cache/trivy" -v "$mount:$target:ro" \
      "aquasec/trivy:$TRIVY_VERSION" config --skip-dirs '**/.terraform' -q "$@" "$target"
  fi
}

FAILED=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; FAILED=1; }
warn() { printf '  WARN  %s\n' "$1"; }

# ---- which stacks ----
if [[ $ALL -eq 1 ]]; then
  CHANGED_FILES="$(git ls-files -co --exclude-standard -- infra .github)"
else
  CHANGED_FILES="$( { git diff --name-only "$BASE"...HEAD -- infra .github; \
                      git diff --name-only -- infra .github; \
                      git ls-files -o --exclude-standard -- infra .github; } | sort -u)"
fi
STACKS="$(printf '%s\n' "$CHANGED_FILES" | grep -E '^infra/.+\.(tf|hcl)$' | xargs -n1 dirname 2>/dev/null | sort -u)"
# Only directories that are Terraform roots (contain .tf files) and still exist.
STACKS="$(for d in $STACKS; do ls "$d"/*.tf >/dev/null 2>&1 && echo "$d"; done)"

echo "== tf-review automated checks (base: $([[ $ALL -eq 1 ]] && echo all || echo "$BASE"))"
if [[ -z "$STACKS" ]]; then
  echo "  No changed Terraform stacks. Use --all to check everything."
fi

for stack in $STACKS; do
  echo
  echo "== $stack"

  # fmt: tracked and new files only, so the owner's gitignored terraform.tfvars never fails the check.
  tf_files="$(git ls-files -co --exclude-standard -- "$stack" | grep -E '\.tf$')"
  # shellcheck disable=SC2086 # repo paths have no spaces; word splitting is intended
  if out="$(tf fmt -check -diff $tf_files 2>&1)"; then
    pass "terraform fmt"
  else
    fail "terraform fmt"; printf '%s\n' "$out" | sed 's/^/        /' | head -40
  fi

  if out="$(tf -chdir="$stack" init -backend=false -input=false -no-color 2>&1)"; then
    if out="$(tf -chdir="$stack" validate -no-color 2>&1)"; then
      pass "terraform validate"
    else
      fail "terraform validate"; printf '%s\n' "$out" | sed 's/^/        /' | head -40
    fi
  else
    fail "terraform init -backend=false"; printf '%s\n' "$out" | sed 's/^/        /' | head -40
  fi

  # Lock file must cover the platforms people and CI run on.
  if [[ -f "$stack/.terraform.lock.hcl" ]]; then
    # Each platform adds an h1 hash; fewer than 3 per provider means some platform is missing.
    h1_per_provider="$(awk '/^provider /{p=$2} /"h1:/{c[p]++} END{for (k in c) print k, c[k]}' "$stack/.terraform.lock.hcl")"
    if awk '{ if ($2 < 3) bad=1 } END { exit bad }' <<<"$h1_per_provider"; then
      pass "lock file has hashes for 3+ platforms"
    else
      warn "lock file may miss platforms; run: terraform providers lock -platform=darwin_arm64 -platform=linux_amd64 -platform=linux_arm64"
    fi
  else
    fail "no .terraform.lock.hcl committed"
  fi

  # Trivy with the inline skips honoured.
  if out="$(trivy_config "$stack" --exit-code 1 --format table 2>&1)"; then
    pass "trivy config (with inline skips)"
  else
    fail "trivy config"; printf '%s\n' "$out" | grep -vE '^\s*$' | sed 's/^/        /' | head -60
  fi

  # Stale skips: an ignore whose check no longer fires is noise and hides intent.
  skip_ids="$(grep -hoE 'trivy:ignore:(AVD-)?AWS-[0-9]+' "$stack"/*.tf 2>/dev/null | sed -E 's/.*(AWS-[0-9]+)/\1/' | sort -u)"
  if [[ -n "$skip_ids" ]]; then
    rm -rf "$WORK/strip" && mkdir -p "$WORK/strip"
    cp "$stack"/*.tf "$WORK/strip/"
    sed -i.bak '/trivy:ignore/d' "$WORK/strip/"*.tf && rm -f "$WORK/strip/"*.bak
    found="$(trivy_config "$WORK/strip" --format json 2>/dev/null \
      | python3 -I -c 'import sys,json; d=json.load(sys.stdin); print("\n".join(sorted({m["ID"] for r in d.get("Results",[]) for m in r.get("Misconfigurations",[]) or []})))')"
    stale=""
    for id in $skip_ids; do grep -qx "$id" <<<"$found" || stale+="$id "; done
    if [[ -z "$stale" ]]; then
      pass "every trivy skip matches a real finding ($(echo $skip_ids | tr '\n' ' '))"
    else
      fail "stale trivy skips (check no longer fires): $stale"
    fi
    # Every skip needs a reason on the same line.
    bare="$(grep -nE 'trivy:ignore:(AVD-)?AWS-[0-9]+[[:space:]]*$' "$stack"/*.tf || true)"
    [[ -z "$bare" ]] && pass "every trivy skip has a justification" || { fail "trivy skips without a justification:"; sed 's/^/        /' <<<"$bare"; }
  fi
done

# ---- leaks: public repo ----
echo
echo "== leak scan (changed files)"
leak_files="$(printf '%s\n' "$CHANGED_FILES" | grep -vE '(\.terraform\.lock\.hcl|\.terraform/)' | while read -r f; do [[ -f "$f" ]] && echo "$f"; done)"
if [[ -n "$leak_files" ]]; then
  hits="$( { grep -nHE '\b[0-9]{12}\b' $leak_files; \
            grep -nHiE '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' $leak_files | grep -viE '@(example\.(com|org|net)|users\.noreply\.github\.com|anthropic\.com)|noreply@|<[^>]*@[^>]*>' ; \
            grep -nHE '(AKIA|ASIA)[A-Z0-9]{16}' $leak_files; } 2>/dev/null | sort -u)"
  # Real tfvars or backend configs must never be tracked.
  tracked_cfg="$(git ls-files -- '*.tfvars' 'backend.hcl' '**/backend.hcl' '*.tfstate' '*.tfstate.*' | grep -v '\.example$' || true)"
  if [[ -z "$hits" && -z "$tracked_cfg" ]]; then
    pass "no account IDs, emails, access keys, tfvars, state or backend configs in git"
  else
    [[ -n "$hits" ]] && { fail "possible leaks (account ID / email / access key):"; sed 's/^/        /' <<<"$hits"; }
    [[ -n "$tracked_cfg" ]] && { fail "tracked files that must stay local:"; sed 's/^/        /' <<<"$tracked_cfg"; }
  fi
else
  echo "  (no changed files)"
fi

echo
[[ $FAILED -eq 0 ]] && echo "RESULT: all automated checks passed" || echo "RESULT: automated checks FAILED"
exit $FAILED
