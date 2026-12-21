---
name: tf-review
description: Review Terraform changes in this repo before they go to the owner for plan/apply. Runs fmt, validate, Trivy (including stale-skip detection) and a leak scan, then reviews the diff against the project's security, IAM, network, cost and teardown rules, and reports a verdict plus what the owner should expect in `terraform plan`. Use it whenever infra/** changes, before opening or updating an infra PR, when the user types /tf-review, or asks to "review the terraform", "check this before I apply", "is this safe to plan/apply", or wants a second look at IAM, security groups or Cloudflare/TLS config, even if they don't name the skill.
---

# tf-review

Review Terraform on the current branch so the owner can run `make *-plan` / apply with confidence.
The owner applies; this review never does. It catches what a human reviewer would otherwise have to
catch in the PR or, worse, in a failed apply or a surprise bill.

## Ground rules

- Never run `terraform apply`, `destroy`, `import`, `state` commands or anything that changes AWS or
  Cloudflare. `plan` only if the user explicitly asks and names an `AWS_PROFILE`.
- SPEC.md is the source of truth. If the code and SPEC disagree, report it; don't silently pick one.
- Public repo: when quoting findings, mask account IDs (`<acct>`), emails and domains.

## Steps

1. **Scope.** Work out what changed: `git diff --stat origin/main...HEAD -- infra .github` plus
   uncommitted changes. If reviewing a PR by number, `gh pr diff <n>`. Read every changed `.tf`
   file in full, not just the hunks: IAM and security group mistakes hide in unchanged context.

2. **Automated checks.** Run the bundled script from the repo root:
   ```bash
   .claude/skills/tf-review/scripts/check.sh            # changed stacks vs origin/main
   .claude/skills/tf-review/scripts/check.sh --all      # every stack
   ```
   It runs `terraform fmt -check` (tracked files only, so the owner's local tfvars never fails it),
   `init -backend=false` + `validate`, a lock-file platform check, Trivy config, a stale/unjustified
   skip check, and a leak scan. It uses local `terraform`/`trivy` or pinned Docker images, and never
   needs AWS credentials. A failure here is a blocker until fixed or explained.

3. **Manual review.** Go through `references/checklist.md` for every changed stack. It encodes this
   project's rules (IAM path + boundary, Cloudflare-only ingress, destroyability, cost traps). Judge
   each item against the code; skip items that don't apply and say so briefly. Think about how the
   change fails, not only whether it matches a rule: what does apply do on the first run, on a second
   run, and on `make destroy`?

4. **Predict the plan.** From the diff, write what the owner should see: resources to add, change
   in place, and replace/destroy. Call out anything that forces replacement (renamed resources
   without a `moved` block, changed `name`, subnet/AZ changes, `for_each` key changes) because those
   are the surprises that cause downtime or data loss.

5. **Offline render (when IAM or policy JSON changed).** Policy documents often show as "known after
   apply". To read the real JSON, copy the stack to a temp dir, replace the account-ID data source
   and computed ARNs with fixed fake values, add a provider override with fake credentials and
   `skip_credentials_validation`/`skip_requesting_account_id`, then `plan -refresh=false` and inspect
   `terraform show -json`. Never point this at real credentials.

6. **Report** using the format below. Fix nothing unless asked; if the user asks for fixes, make
   them, then rerun step 2.

## Report format

```
## tf-review: <branch or PR>, <stacks>

**Verdict:** Ready for plan | Fix first | Needs a decision

### Automated checks
<one line per check: PASS/FAIL/WARN, with the failing output trimmed>

### Findings
1. **[blocker|should-fix|nit] <short title>** (`path:line`)
   What is wrong, the concrete failure (what breaks, leaks, costs or escalates), and the fix.

### Expected `terraform plan`
- Add: <n> (<notable resources>)
- Change in place: <...>
- Replace/destroy: <none, or each one and why it is safe>

### Owner checklist before apply
<only items the owner must do or verify: tfvars values, secrets to fill, manual Cloudflare settings,
costs that start ticking>
```

Severity: **blocker** = security hole, privilege escalation, leak, data loss, broken apply or
destroy. **should-fix** = rule violation or real risk with a workaround. **nit** = style. Keep nits
few; the owner reads this before every apply.
