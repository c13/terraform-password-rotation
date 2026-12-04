# Design decisions

Short decision records for the dual-password module. Each record states
the decision, the alternatives that were considered and why they were
rejected.

---

## ADR-001: Physical slots plus an `active_slot` pointer

**Decision.** Store the two passwords in two physical slots, `a` and `b`
(`random_password.slot["a"]`, `random_password.slot["b"]`). Neither slot
is "active" or "backup" by itself. The input `active_slot` says which
slot is active, and the other one is the backup.

**Why.** Storage is separate from role. A swap only changes which slot
the outputs read from, so it never touches a password resource and can't
regenerate anything (R3). A rotation only touches one physical slot (R2).

**Rejected.** Resources named `active` and `backup`. A swap would then have
to move values between resources. `random_password` can't take a value
from another resource, so a swap would turn into regeneration or would
need `moved`/state surgery.

---

## ADR-002: Inputs describe the desired state, not commands

**Decision.** Two inputs describe the complete password state:

- `active_slot` (`"a"` | `"b"`)
- `slot_versions` (`{ a = <n>, b = <n> }`), the generation number of each
  slot, used as the `random_password` keeper

To rotate the backup, bump the version of the backup slot (the module
exposes it as `backup_slot`). To swap, flip `active_slot`. Unchanged inputs
always produce "No changes." (R4), and each operation is a one-line,
reviewable change in `terraform.tfvars`.

**Alternatives considered:**

1. **One shared rotation token** (`backup_rotation_id`, as sketched in
   TASK.md §4.2). The token has to regenerate whichever slot is the
   backup *at that moment*. To keep the other slot untouched, the module
   would have to remember the token value each slot last saw. Without that
   memory, any wiring either regenerates the active password on the
   first rotation after a swap, or regenerates the demoted password
   during the swap itself. Both break R2/R3.
2. **Remember previous inputs in state** (`terraform_data` with
   `ignore_changes`, read back on the next plan). At plan time Terraform
   only exposes the prior value of a resource that is *not* changing in
   that plan, and computing a resource's new value from its own old value
   is a dependency cycle. The workable variants need hidden bookkeeping
   applies and are hard to reason about. Rejected as too clever for what
   it buys.
3. **One-shot flags** (`rotate_backup = true`, `swap = true`). These are not
   idempotent: a flag left at `true` rotates or swaps again on every
   apply, and resetting it needs the same memory as option 2.
4. **`terraform apply -replace=...`**. This works, but the change lives on a
   command line instead of in code review, and the operator has to know
   the resource address of the current backup. It is still possible, and
   the plan guard checks it (ADR-003).
5. **Append-only operation log** (`operations = ["rotate", "swap", ...]`).
   It is fully declarative and keeps the order of operations, but the input
   grows forever and is harder to read than the state it describes.

**Consequence.** The caller must bump the *backup* slot's version. The
module makes this easy (`backup_slot` output), and ADR-003 catches mistakes.

---

## ADR-003: Rotate + swap guard runs on the plan, outside Terraform

**Decision.** `scripts/plan-guard.sh` reads `terraform show -json
<planfile>` and rejects a plan that:

1. replaces a password slot **and** changes the active slot (bonus
   requirement),
2. replaces the password in the **active** slot, unless
   `ALLOW_ACTIVE_ROTATION=true` is set on purpose (leaked password,
   `length` change),
3. changes a password slot but does not contain the module's
   `terraform_data.active_slot` marker (a `-target` plan). Without the
   marker the guard can't tell which slot is active, so it fails closed,
   or
4. deletes a password slot without recreating it (destroy, a removed
   module instance, a renamed module without `moved`), unless
   `ALLOW_DESTROY=true` is set. Otherwise a rename would silently replace
   the active password: the old instance is only deleted and the new one
   only created, so neither looks like a rotation.

`scripts/safe-apply.sh` runs plan → guard → apply of that same saved plan.

**Why outside Terraform.** "Rotate and swap at the same time" is a
statement about the *difference* between the applied state and the new
inputs. Variable validations and preconditions only see the new values,
and `check` blocks can only warn, not block. The plan JSON has both
`before` and `after` for every resource, so the comparison is easy and
exact there. The task allows an external tool for this.

**How the guard finds the module.** The module keeps a
`terraform_data.active_slot` resource with the active slot as its input.
A swap therefore shows up in the plan as a resource change with `before`
and `after` values. The guard groups by `module_address`, so several
module instances in one root are checked independently.

**Roles follow the applied marker.** The outputs pick the active and the
backup slot from `terraform_data.active_slot.output`, not from
`var.active_slot`. A swap takes effect only when the marker is applied, so
a partial apply that skips it (`-target` on a slot, with or without the
guard) can't promote a password or report a different `active_slot` than
the slot `active_password` comes from. The cost: during a swap the role
outputs are unknown in the plan and known after apply.

**Trade-offs.**
- A plain `terraform apply` skips the guard. In a pipeline, the guard
  should be a required step between `plan` and `apply` (that is what
  `safe-apply.sh` does).
- Needs `jq`.

---

## ADR-004: Every operation converges in one apply

**Decision.** Create, rotate and swap each reach their final state in a
single apply. The common "rotate, then promote" flow takes two applies by
design: the guard forbids doing both in one apply.

**Why this meets "max two applies" (R5).** No operation needs a follow-up
apply to settle bookkeeping, and the strictest flow the guard allows
(rotate → swap) is exactly two applies. `tests/plan_guard_test.sh` walks
that flow and checks the state after each apply.

**Why rotate and swap must be separate.** For a zero-downtime credential
change, the new password first has to be deployed to the target system as
the backup, then promoted. Rotating and swapping in one step would make a
password active before anything had a chance to accept it.

---

## ADR-005: Substrate agnostic, `hashicorp/random` only

**Decision.** The module only depends on `hashicorp/random` and Terraform
built-ins (`terraform_data`), and has no provider configuration. It
produces values. Writing them to Vault, AWS Secrets Manager, a Kubernetes
Secret or a database user is the consumer's job, done through the
outputs.

---

## ADR-006: Secrets handling

- `active_password` and `backup_password` are `sensitive` outputs.
- `random_password` results live in the Terraform state in plain text. Use
  an encrypted remote backend with restricted access.
- Saved plans and `terraform show -json` also contain the passwords in
  plain text. `safe-apply.sh` keeps the plan in a private (`umask 077`)
  temp dir that is deleted on exit, and only ever pipes the JSON to the
  guard.
- Ephemeral resources and write-only attributes (Terraform 1.10+/1.11+)
  would keep the values out of state. They are out of scope, though: here the
  passwords must persist between runs, and consumers read them from the
  module outputs.

---

## ADR-007: Tooling

- **Tests:** `terraform test` with sequential `apply` runs that compare
  outputs across runs (`run.<name>.<output>`), plus a bash end-to-end test
  for the guard against real plans. Terraform >= 1.6 is required for this.
- **Lock file:** not committed. This is a reusable module, and the lock file
  belongs to the root module that consumes it.
- **`for_each` over slots** instead of two resource blocks: both slots stay
  identical by construction, and `random_password.slot[var.active_slot]`
  maps role to slot without conditionals.
