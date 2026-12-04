#!/usr/bin/env bash
# Plan, check the plan with plan-guard.sh, then apply exactly that plan.
#
# Run it from the root module directory. Extra arguments go to
# `terraform plan` (e.g. -var, -var-file, -replace).
#
# Environment:
#   TERRAFORM              terraform binary (default: terraform)
#   AUTO_APPROVE=true      apply without asking
#   ALLOW_ACTIVE_ROTATION  passed through to plan-guard.sh
#   ALLOW_DESTROY          passed through to plan-guard.sh
#
# The saved plan and its JSON contain the passwords in plain text, so the
# plan lives in a private temp dir that is removed on exit, and the JSON
# is only ever piped.
set -euo pipefail

tf="${TERRAFORM:-terraform}"
guard="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/plan-guard.sh"

umask 077
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
plan="$workdir/tfplan"

"$tf" plan -input=false -out="$plan" "$@"
"$tf" show -json "$plan" | "$guard"

if [[ "${AUTO_APPROVE:-false}" != "true" ]]; then
  read -r -p "Apply this plan? [y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || { echo "Aborted."; exit 1; }
fi

"$tf" apply -input=false "$plan"
