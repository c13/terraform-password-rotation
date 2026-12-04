locals {
  slots       = toset(["a", "b"])
  backup_slot = var.active_slot == "a" ? "b" : "a"
}

# Two physical password slots. Neither slot is "active" or "backup" by
# itself: the role is assigned by var.active_slot, so a swap only re-points
# the outputs and never touches these resources.
#
# A slot is regenerated only when its keeper changes, i.e. when the caller
# explicitly bumps that slot's version. Any other run is a no-op.
resource "random_password" "slot" {
  for_each = local.slots

  length           = var.length
  special          = var.special
  override_special = var.override_special

  keepers = {
    version = tostring(var.slot_versions[each.key])
  }
}

# Records which slot is active in state. It holds no secret. It makes a swap
# visible as a resource change in the plan (not only as an output change),
# which lets scripts/plan-guard.sh compare the previous and the new active
# slot and reject a plan that rotates and swaps at the same time.
resource "terraform_data" "active_slot" {
  input = var.active_slot
}
