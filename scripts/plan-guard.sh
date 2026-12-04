#!/usr/bin/env bash
# Reject unsafe dual-password plans.
#
# Reads the JSON form of a saved plan (`terraform show -json <planfile>`)
# from a file argument or stdin and checks every dual-password module
# instance in it:
#
#   1. A plan must not rotate a password and swap the slots at the same
#      time (bonus requirement / AC7).
#   2. A plan must not regenerate the password in the active slot. Set
#      ALLOW_ACTIVE_ROTATION=true to allow it on purpose (e.g. the active
#      password leaked, or `length` was changed).
#   3. A plan that changes a password slot must also contain the module's
#      terraform_data.active_slot marker. Without it (e.g. `-target` on a
#      slot) the guard cannot tell which slot is active, so it fails
#      closed instead of letting the plan through.
#   4. A plan must not delete a password slot without recreating it
#      (`terraform destroy`, a removed module instance, or a renamed module
#      without a `moved` block). The next create would silently replace the
#      active password. Set ALLOW_DESTROY=true to allow it on purpose.
#
# Terraform cannot compare new inputs with previously applied ones at plan
# time, but the plan JSON carries both the prior and the planned values,
# so the check is done here.
#
# Exit codes: 0 = safe, 1 = rejected, 2 = usage or input error.
#
# The plan JSON contains the passwords in plain text: pipe it in, do not
# write it to disk.
#
# Usage:
#   terraform show -json tfplan | scripts/plan-guard.sh
#   scripts/plan-guard.sh plan.json
set -euo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "plan-guard: jq is required" >&2
  exit 2
fi

input="${1:--}"
allow_active="${ALLOW_ACTIVE_ROTATION:-false}"
allow_destroy="${ALLOW_DESTROY:-false}"

# One object per dual-password module instance, identified by its
# terraform_data.active_slot marker or its random_password.slot resources.
report="$(jq -e -c --arg allow_active "$allow_active" --arg allow_destroy "$allow_destroy" '
  def replaced: (.change.actions | index("delete")) and (.change.actions | index("create"));

  def slot: .type == "random_password" and .name == "slot";
  def marker: .type == "terraform_data" and .name == "active_slot";

  (.resource_changes // []) as $rc
  # Every module instance that has a marker or a password slot in the plan.
  | [ $rc[] | select(marker or slot) | (.module_address // "") ] | unique
  | [ .[] as $mod
      | ([ $rc[] | select((.module_address // "") == $mod and marker) ] | first) as $marker
      | ($marker.change.before.input // null) as $prev
      | ($marker.change.after.input // null) as $next
      | [ $rc[]
          | select((.module_address // "") == $mod and slot and replaced)
          | .index ] as $rotated
      | [ $rc[]
          | select((.module_address // "") == $mod and slot
                   and (.change.actions != ["no-op"]) and (.change.actions != ["read"]))
          | .index ] as $touched
      | [ $rc[]
          | select((.module_address // "") == $mod and slot and .change.actions == ["delete"])
          | .index ] as $deleted
      | ($prev != null and $next != null and $prev != $next) as $swap
      | {
          module: (if $mod == "" then "(root module)" else $mod end),
          prev: $prev,
          next: $next,
          rotated: $rotated,
          errors: (
            [ if ($deleted | length) > 0 and $allow_destroy != "true" then
                "deletes password slot(s) \($deleted | join(", ")) without recreating them (destroy, removed module instance, or renamed module without a moved block); set ALLOW_DESTROY=true if this is intended"
              else empty end,
              if $marker == null and ($touched | length) > 0 then
                "changes password slot(s) \($touched | join(", ")) but the plan does not include terraform_data.active_slot, so the active slot cannot be checked (was -target used?); plan the whole module instead"
              else empty end,
              if $swap and ($rotated | length) > 0 then
                "rotates slot(s) \($rotated | join(", ")) and swaps active slot \($prev) -> \($next) in the same plan; apply the rotation and the swap separately"
              else empty end,
              if ($swap | not) and $prev != null and ($rotated | index($prev)) and $allow_active != "true" then
                "regenerates the ACTIVE password (slot \($prev)); rotate the backup slot instead, or set ALLOW_ACTIVE_ROTATION=true if this is intended"
              else empty end
            ]
          )
        }
    ]
' "$input")" || {
  echo "plan-guard: could not parse plan JSON (expected output of \`terraform show -json <planfile>\`)" >&2
  exit 2
}

if [[ "$(jq 'length' <<<"$report")" -eq 0 ]]; then
  echo "plan-guard: no dual-password module found in plan, nothing to check"
  exit 0
fi

jq -r '.[] |
  "plan-guard: \(.module): active slot \(.prev // "(new)") -> \(.next // "(destroyed)"), rotated: \(if (.rotated | length) > 0 then (.rotated | join(", ")) else "none" end)"
' <<<"$report"

errors="$(jq -r '.[] | .module as $m | .errors[] | "plan-guard: REJECTED: \($m) \(.)"' <<<"$report")"
if [[ -n "$errors" ]]; then
  echo "$errors" >&2
  exit 1
fi

echo "plan-guard: OK"
