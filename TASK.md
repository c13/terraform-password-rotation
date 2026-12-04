# Case Study — Platform Engineer: Terraform Password Rotation Module

## 1. Goal

Build a **Terraform module** that manages two random passwords:

| Slot     | Purpose                                              |
|----------|------------------------------------------------------|
| `active` | The password currently in use by consumers           |
| `backup` | The standby password, ready to be promoted to active |

The module must be **substrate agnostic**. It must not depend on any cloud provider, secret store or runtime, so only the `hashicorp/random` provider and Terraform built-ins are allowed. It must reach the desired state in **no more than two `terraform apply` runs**.

---

## 2. Requirements

### R1 — Password generation
- The first `apply` creates **two** random passwords.
- One is exposed as `active` and the other as `backup`.

### R2 — Backup password rotation
- The caller can **regenerate the backup password only**.
- The active password **must not change** during a backup rotation.

### R3 — Password swap
- The caller can **swap** the two passwords: the backup becomes active and the active becomes the backup.
- A swap **must not generate** a new value. The existing values only trade places.

### R4 — Idempotency
- A repeated `plan`/`apply` with unchanged inputs gives **"No changes."**
- A password is regenerated **only** when an outside input explicitly asks for it.

### R5 — Two applies at most
- Any requested change (initial create, rotate, swap) reaches its final state within **two** `terraform apply` runs.

### Bonus — Rotate and swap are mutually exclusive
- Asking for a rotation **and** a swap in the same run must **fail** with a clear error.
- An external tool (wrapper script, CI check, policy engine, etc.) is allowed for this.

---

## 3. Acceptance criteria

| #   | Scenario                                | Expected result                                                                   |
|-----|-----------------------------------------|-----------------------------------------------------------------------------------|
| AC1 | `init` + `apply` on an empty state      | Two passwords created; `active` ≠ `backup`                                        |
| AC2 | `apply` again with the same inputs      | `No changes.`                                                                     |
| AC3 | Request a backup rotation               | Only `backup` changes; `active` stays byte-for-byte identical                     |
| AC4 | Request a swap                          | `active_new == backup_old` and `backup_new == active_old`; no resource replaced   |
| AC5 | Rotate, then swap (separate runs)       | The freshly rotated backup becomes active; the old active becomes the backup      |
| AC6 | Swap, then rotate (separate runs)       | Only the password currently in the backup position is regenerated                 |
| AC7 | Request rotate **and** swap together    | Plan/apply is refused with a clear error message (bonus)                          |
| AC8 | Any scenario above                      | Final state reached in ≤ 2 applies                                                |

---

## 4. Suggested design

> This is the initial sketch. The final design differs: rotation uses
> per-slot versions instead of a single `backup_rotation_id`. See
> [docs/decisions.md](docs/decisions.md) (ADR-002) for why.

### 4.1 Core idea: physical slots vs. logical roles
Keep the **storage** separate from the **role**:

- Two physical passwords, `slot_a` and `slot_b` (`random_password` resources), each with its own `keepers` map.
- One input, `active_slot` (`"a"` | `"b"`), says which physical slot is currently `active`.

So:

- **Swap** = flip `active_slot`. Only the outputs change, so no resource is replaced and no new value is generated.
- **Rotate backup** = change the `keepers` value of whichever slot is *currently* the backup. `random_password` is replaced only when its keepers change, so this regenerates that one slot alone.
- **Idempotency** comes for free, because `random_password` only changes when its keepers change.

### 4.2 Proposed interface

```hcl
# variables.tf
variable "active_slot" {
  description = "Which physical slot is the active password: \"a\" or \"b\". Flip to swap."
  type        = string
  default     = "a"
  validation {
    condition     = contains(["a", "b"], var.active_slot)
    error_message = "active_slot must be \"a\" or \"b\"."
  }
}

variable "backup_rotation_id" {
  description = "Opaque token. Change it (e.g. increment, timestamp) to regenerate the backup password."
  type        = string
  default     = "0"
}

variable "length"  { type = number default = 32 }
variable "special" { type = bool   default = true }
```

```hcl
# outputs.tf
output "active_password" { value = <active slot result>  sensitive = true }
output "backup_password" { value = <backup slot result>  sensitive = true }
output "active_slot"     { value = var.active_slot }
```

### 4.3 The tricky part: keepers must follow the backup slot
If `backup_rotation_id` were wired into a fixed slot, then rotating after a swap would regenerate the **active** password. That is wrong.

Each slot therefore needs its **own** rotation keeper, and only the slot that is currently the backup takes the new token. The slot that is currently active must keep its last token. Options:

1. **Per-slot rotation inputs** (`rotation_id_a`, `rotation_id_b`) plus a validation that only the backup slot's id may change. This is the simplest and fully declarative, but it puts the burden on the caller.
2. **Remember the last-applied token** in a `terraform_data` resource. The active slot keeps its stored token and the backup slot gets the new one. Check the plan with care: this is where the **"max two applies"** limit can come into play.
3. **`ignore_changes` on keepers** for the active slot. Not possible as written, because `lifecycle` cannot be dynamic in Terraform, so this would need two resource blocks per slot. Document it if you rule it out.

Pick one, and **explain in the README why it satisfies R2–R5**.

### 4.4 Bonus: blocking rotate + swap in one run
Terraform validation only sees the *new* inputs, not the previous ones, so "both changed at once" has to compare against stored state. Possible approaches:

- **`terraform_data` + `precondition`**: store the last `active_slot` and `backup_rotation_id`, then fail a `lifecycle.precondition` when both differ from the stored values. Confirm that the stored value is still the *old* one at plan time.
- **`check` block**: only gives warnings, so it is not enough on its own to *block*.
- **External guard** (explicitly allowed): a wrapper script or CI step that runs `terraform plan -out` → `terraform show -json` → `jq`/OPA `conftest`. It rejects a plan that changes both the backup's keepers and `active_slot`.

---

## 5. Deliverables

```
terraform-password-rotation/
├── README.md                     # usage, rotate/swap runbook, limitations
├── docs/
│   └── decisions.md              # design decisions and rejected alternatives
├── modules/
│   └── dual-password/
│       ├── versions.tf           # terraform >= 1.6, hashicorp/random pinned
│       ├── variables.tf
│       ├── main.tf
│       ├── outputs.tf
│       └── tests/
│           └── dual_password.tftest.hcl   # `terraform test` covering AC1–AC6
├── examples/
│   └── basic/                    # root module calling the module
├── scripts/
│   ├── plan-guard.sh             # (bonus) rejects rotate+swap in one plan
│   └── safe-apply.sh             # plan -> guard -> apply
└── tests/
    └── plan_guard_test.sh        # guard end-to-end test (AC7)
```

---

## 6. Implementation checklist

- [x] Scaffold repo + `versions.tf` (pin Terraform and `hashicorp/random`)
- [x] Two `random_password` slots with per-slot `keepers`
- [x] `active_slot` input with validation; map the slots to the `active`/`backup` outputs
- [x] Backup-only rotation wiring (see §4.3), confirmed after a swap as well
- [x] Mark outputs `sensitive = true`
- [x] Check idempotency: second `apply` → `No changes.`
- [x] Bonus: rotate + swap guard (`scripts/plan-guard.sh`, tested by `tests/plan_guard_test.sh`)
- [x] `terraform test` file covering AC1–AC6 (use `command = apply` runs in sequence); AC7 is covered by the plan guard test
- [x] `terraform fmt -recursive` + `terraform validate` (optionally `tflint`)
- [x] README: how to rotate, how to swap, why ≤ 2 applies, known limitations

---

## 7. Notes & limitations to mention in the README

- **Secrets in state**: `random_password` values are stored in plaintext in the Terraform state. Recommend an encrypted remote backend with restricted access. On newer Terraform, ephemeral resources and write-only attributes can avoid persisting values, but that changes how consumers read the password.
- **Substrate agnostic**: the module only produces values. Pushing them to Vault, AWS Secrets Manager, a K8s Secret and so on is the consumer's job, through the outputs.
- **Two-apply semantics**: say which scenarios need a second apply, if any, and why.
- **Consumer rollout**: a typical zero-downtime flow is *rotate backup → roll the new credential out to the target system → swap*. That is why rotate and swap should be separate steps (bonus requirement).
