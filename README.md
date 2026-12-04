# terraform-password-rotation

A Terraform module that manages two random passwords, **active** and
**backup**, with:

- **generation**: two passwords on the first apply
- **backup rotation**: regenerate only the backup password
- **swap**: promote the backup to active and demote the active to backup,
  without regenerating anything
- **idempotency**: nothing changes unless the caller asks for it
- **guard** (bonus): a rotation and a swap can't happen in the same apply

The module is substrate agnostic: it only uses `hashicorp/random` and
Terraform built-ins. Every operation converges in a single apply.

## How it works

```
                 slot_versions = { a = 3, b = 4 }
                         │              │
              ┌──────────▼───┐   ┌──────▼───────┐
              │  slot "a"    │   │  slot "b"    │   random_password,
              │  version 3   │   │  version 4   │   keepers = { version }
              └──────┬───────┘   └──────┬───────┘
                     │                  │
   active_slot = "a" ├──► active_password
                     └──────────────────┴──► backup_password
```

- The two **physical slots** only change when their own version changes.
- **`active_slot`** decides which slot is exposed as the active password.

| Operation      | Change in inputs                                  | What Terraform does                               |
|----------------|---------------------------------------------------|---------------------------------------------------|
| Rotate backup  | bump `slot_versions[<backup_slot>]`               | replaces that one `random_password`               |
| Swap           | flip `active_slot`                                | updates a `terraform_data` marker; outputs swap   |
| Anything else  | nothing                                           | `No changes.`                                     |

The reasoning behind this design, and the alternatives that were rejected,
are in [docs/decisions.md](docs/decisions.md).

## Requirements

- Terraform >= 1.6
- `hashicorp/random` >= 3.6, < 4.0
- `jq` and `bash` for the plan guard

## Usage

```hcl
module "db_password" {
  # Pin a release tag (or a commit SHA) so upgrades are explicit.
  source = "github.com/c13/terraform-password-rotation//modules/dual-password?ref=v1.0.0"

  active_slot   = var.active_slot
  slot_versions = var.slot_versions
}
```

```hcl
# terraform.tfvars: the single source of truth for the password state
active_slot = "a"

slot_versions = {
  a = 0
  b = 0
}
```

A complete root module is in [examples/basic](examples/basic).

### Inputs

| Name               | Type          | Default            | Description                                                                 |
|--------------------|---------------|--------------------|-----------------------------------------------------------------------------|
| `active_slot`      | `string`      | `"a"`              | Slot holding the active password (`"a"` or `"b"`). Flip it to swap.         |
| `slot_versions`    | `map(number)` | `{ a = 0, b = 0 }` | Generation per slot. Bump the backup slot's version to rotate it.           |
| `length`           | `number`      | `32`               | Password length (>= 16). Changing it regenerates **both** passwords.        |
| `special`          | `bool`        | `true`             | Include special characters. Changing it regenerates **both** passwords.     |
| `override_special` | `string`      | `null`             | Custom set of special characters. Changing it regenerates **both** passwords. |

### Outputs

| Name              | Sensitive | Description                                              |
|-------------------|-----------|----------------------------------------------------------|
| `active_password` | yes       | The password currently in use.                           |
| `backup_password` | yes       | The standby password.                                    |
| `active_slot`     | no        | Slot holding the active password.                        |
| `backup_slot`     | no        | Slot holding the backup password: bump this one to rotate. |
| `slot_versions`   | no        | Current generation per slot.                             |

## Runbook

Run all plans through the guard, from the root module directory:

```bash
../../scripts/safe-apply.sh           # plan -> plan-guard -> apply the same plan
```

In CI, run the guard as a required step between `plan` and `apply`:

```bash
terraform plan -out=tfplan
terraform show -json tfplan | scripts/plan-guard.sh
terraform apply tfplan
```

### Rotate the backup password

```bash
terraform output backup_slot          # e.g. "b"
```

Bump that slot's version in `terraform.tfvars` (`b = 0` → `b = 1`) and
apply. Only the backup password changes.

### Swap active and backup

Flip `active_slot` (`"a"` → `"b"`) and apply. No password is regenerated:
the backup becomes active and the old active becomes the backup.

### Recommended zero-downtime flow (two applies)

1. **Rotate** the backup and apply.
2. Roll the new backup password out to the target system (for example,
   add it as a second accepted credential).
3. **Swap** and apply. Clients now use the new password, and the old one is
   still available as the backup for a rollback.

The guard rejects steps 1 and 3 in the same apply.

### Emergency: replace the active password

If the active password has leaked, bump the active slot's version and
apply with the override:

```bash
ALLOW_ACTIVE_ROTATION=true ../../scripts/safe-apply.sh
```

## How the requirements are met

| Requirement                         | How                                                                                         |
|-------------------------------------|---------------------------------------------------------------------------------------------|
| Generate two passwords              | `random_password.slot` with `for_each = ["a", "b"]`                                         |
| Rotate the backup only              | Each slot is keyed by its own version; bumping one version replaces one resource            |
| Swap                                | `active_slot` re-points the outputs; password resources are untouched                       |
| Idempotent                          | Keepers only change on an explicit version bump; unchanged inputs give `No changes.`        |
| At most two applies                 | Every operation takes one apply; rotate → swap takes two                                    |
| Substrate agnostic                  | Only `hashicorp/random` and `terraform_data`; no provider configuration                     |
| Bonus: no rotate + swap together    | `scripts/plan-guard.sh` compares `before`/`after` in the plan JSON and rejects the plan     |

## Testing

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs on every
push: `terraform fmt -recursive -check`, `terraform validate` for the module
and the example, `tflint` with the recommended ruleset
([.tflint.hcl](.tflint.hcl)), `terraform test` and the plan guard
end-to-end test. All jobs run without cloud credentials, because the
module only uses the `random` provider.

Locally:

```bash
# Module acceptance tests (create, idempotency, rotate, swap, combinations)
cd modules/dual-password && terraform init && terraform test

# Plan guard end-to-end test (needs jq)
tests/plan_guard_test.sh
```

`terraform test` covers AC1–AC6 from [TASK.md](TASK.md).
`tests/plan_guard_test.sh` covers AC7 against real plans, and also the
rotate → swap flow through `safe-apply.sh`.

## Security notes and limitations

- **Secrets in state.** `random_password` stores the passwords in the
  state in plain text. Use an encrypted remote backend with restricted
  access.
- **Secrets in plans.** Saved plan files and `terraform show -json` output
  contain the passwords too. `safe-apply.sh` keeps them in a private temp
  dir and never writes the JSON to disk. Don't store plan artifacts in CI.
- **The guard is opt-in.** A plain `terraform apply` bypasses it, so make
  it a required pipeline step.
- **Partial plans (`-target`).** The guard fails closed: a plan that changes
  a password slot without the module's `terraform_data.active_slot` marker
  is rejected. Even without the guard, the outputs read the roles from the
  applied marker, so a targeted apply can't promote a password or leave
  `active_slot` and `active_password` out of sync.
- **Destroy and rename.** Removing a module instance, `terraform destroy`,
  or renaming the module (or its `for_each` key) without a `moved` block
  deletes both passwords, and the next create replaces the active one.
  The guard rejects such plans unless `ALLOW_DESTROY=true` is set. When
  renaming, add a `moved { from = ..., to = ... }` block instead.
- **`length` / `special` / `override_special` changes** regenerate both passwords, including the
  active one. The guard blocks this unless `ALLOW_ACTIVE_ROTATION=true` is
  set.
- **Special characters.** The provider's default special set includes
  characters such as `@`, `:`, `?` and `#` that break URLs and connection
  strings (DSNs) unless escaped. For such targets set `override_special`,
  e.g. to the URL-safe `"-_.~"`.
- **Delivery is out of scope.** The module only produces the values. Pushing
  them to a secret store or a target system is the consumer's job, through
  the outputs.

## Repository layout

```
.
├── modules/dual-password/        # the module
│   └── tests/                    # terraform test (AC1–AC6)
├── examples/basic/               # root module using the module
├── scripts/
│   ├── plan-guard.sh             # rejects rotate + swap / active rotation
│   └── safe-apply.sh             # plan -> guard -> apply
├── tests/plan_guard_test.sh      # guard end-to-end test (AC7)
├── docs/decisions.md             # design decisions
└── TASK.md                       # task, acceptance criteria, checklist
```
