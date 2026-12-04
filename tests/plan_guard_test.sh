#!/usr/bin/env bash
# End-to-end test for scripts/plan-guard.sh and scripts/safe-apply.sh.
#
# Copies examples/basic into a temp dir, applies a baseline and then checks
# the guard's verdict for each scenario against real plans, including AC7
# (rotate + swap in one plan is rejected). Also walks the recommended
# rotate -> swap flow through safe-apply.sh: two applies, as in AC5/AC8,
# and checks that `-target` can neither bypass the guard nor desync the
# outputs.
#
# Usage: tests/plan_guard_test.sh   (TERRAFORM=/path/to/terraform optional)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tf="${TERRAFORM:-terraform}"
guard="$repo/scripts/plan-guard.sh"
safe_apply="$repo/scripts/safe-apply.sh"

umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp -R "$repo/modules" "$repo/examples" "$work/"
cd "$work/examples/basic"
rm -rf .terraform .terraform.lock.hcl terraform.tfstate*

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

# expect <accept|reject> <description> [plan args...]
expect() {
  local want="$1" desc="$2" rc=0
  shift 2
  "$tf" plan -input=false -no-color -out="$work/tfplan" "$@" >/dev/null
  "$tf" show -json "$work/tfplan" | "$guard" >"$work/guard.log" 2>&1 || rc=$?
  rm -f "$work/tfplan"
  if [[ "$want" == "accept" && $rc -eq 0 ]] || [[ "$want" == "reject" && $rc -eq 1 ]]; then
    pass "$desc"
  else
    fail "$desc (guard exit code $rc)"
    sed 's/^/    /' "$work/guard.log"
  fi
}

output() { "$tf" output -raw "$1"; }

# no_changes <description> [plan args...]: AC2, a plan reports "No changes."
no_changes() {
  local desc="$1" rc=0
  shift
  "$tf" plan -input=false -no-color -detailed-exitcode "$@" >/dev/null || rc=$?
  [[ $rc -eq 0 ]] && pass "$desc" || fail "$desc (plan exit code $rc, want 0)"
}

"$tf" init -input=false -no-color >/dev/null

# Baseline: initial creation passes the guard.
AUTO_APPROVE=true "$safe_apply" -no-color >/dev/null && pass "initial create is accepted" || fail "initial create"
no_changes "AC2: no changes after the initial create" \
  -var 'active_slot=a' -var 'slot_versions={a=0,b=0}'

expect accept "no-op plan" \
  -var 'active_slot=a' -var 'slot_versions={a=0,b=0}'
expect accept "rotate backup (slot b)" \
  -var 'active_slot=a' -var 'slot_versions={a=0,b=1}'
expect accept "swap" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=0}'
expect reject "AC7: rotate backup and swap in one plan" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=1}'
expect reject "rotate the active slot (a)" \
  -var 'active_slot=a' -var 'slot_versions={a=1,b=0}'
expect reject "-replace of the active slot from the CLI" \
  -var 'active_slot=a' -var 'slot_versions={a=0,b=0}' -replace='module.passwords.random_password.slot["a"]'
ALLOW_ACTIVE_ROTATION=true expect accept "rotate the active slot with ALLOW_ACTIVE_ROTATION=true" \
  -var 'active_slot=a' -var 'slot_versions={a=1,b=0}'
expect reject "destroy deletes both passwords" \
  -destroy -var 'active_slot=a' -var 'slot_versions={a=0,b=0}'
ALLOW_DESTROY=true expect accept "destroy with ALLOW_DESTROY=true" \
  -destroy -var 'active_slot=a' -var 'slot_versions={a=0,b=0}'
expect reject "-target: rotate the active slot without the marker in the plan" \
  -var 'active_slot=a' -var 'slot_versions={a=1,b=0}' -target='module.passwords.random_password.slot["a"]'
expect reject "-target: rotate backup and swap without the marker in the plan" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=1}' -target='module.passwords.random_password.slot["b"]'
expect reject "-target: rotate backup and swap with the marker in the plan" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=1}' \
  -target='module.passwords.random_password.slot["b"]' -target='module.passwords.terraform_data.active_slot'
expect accept "-target on the marker only (plain swap)" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=0}' -target='module.passwords.terraform_data.active_slot'

# Recommended flow through safe-apply: rotate, then swap (two applies).
active_before="$(output active_password)"
backup_before="$(output backup_password)"

AUTO_APPROVE=true "$safe_apply" -no-color -var 'active_slot=a' -var 'slot_versions={a=0,b=1}' >/dev/null
rotated="$(output backup_password)"
[[ "$(output active_password)" == "$active_before" && "$rotated" != "$backup_before" ]] \
  && pass "apply 1/2: backup rotated, active unchanged" || fail "apply 1/2: rotation"

AUTO_APPROVE=true "$safe_apply" -no-color -var 'active_slot=b' -var 'slot_versions={a=0,b=1}' >/dev/null
[[ "$(output active_password)" == "$rotated" && "$(output backup_password)" == "$active_before" ]] \
  && pass "apply 2/2: rotated password promoted, old active kept as backup" || fail "apply 2/2: swap"

expect accept "state is stable after rotate + swap" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=1}'
no_changes "AC2: no changes after rotate + swap" \
  -var 'active_slot=b' -var 'slot_versions={a=0,b=1}'

# safe-apply must refuse to apply a rejected plan.
if AUTO_APPROVE=true "$safe_apply" -no-color -var 'active_slot=a' -var 'slot_versions={a=1,b=1}' >/dev/null 2>&1; then
  fail "safe-apply applied a rejected plan"
else
  [[ "$(output active_slot)" == "b" ]] && pass "safe-apply refuses a rejected plan" || fail "state changed after rejected plan"
fi

# Even without the guard, a partial apply that skips the marker must not
# promote a password: the roles follow the applied marker, so the outputs
# stay consistent. Current state: slot b active, slot a backup.
active_before="$(output active_password)"
"$tf" apply -input=false -no-color -auto-approve \
  -var 'active_slot=a' -var 'slot_versions={a=1,b=1}' \
  -target='module.passwords.random_password.slot["a"]' >/dev/null 2>&1
[[ "$(output active_slot)" == "b" && "$(output active_password)" == "$active_before" ]] \
  && pass "targeted apply without the marker does not swap" || fail "targeted apply swapped or desynced the outputs"

echo
if [[ $failures -gt 0 ]]; then
  echo "$failures test(s) failed"
  exit 1
fi
echo "All plan guard tests passed"
