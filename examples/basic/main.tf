terraform {
  required_version = ">= 1.6.0"
}

# The desired password state lives in terraform.tfvars and is changed
# through reviewed commits: bump the backup slot's version to rotate,
# flip active_slot to swap. Run plans through scripts/safe-apply.sh so
# that rotate and swap cannot happen in the same apply.
module "passwords" {
  source = "../../modules/dual-password"

  active_slot   = var.active_slot
  slot_versions = var.slot_versions
}
