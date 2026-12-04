# Acceptance tests for the dual-password module (TASK.md, AC1-AC6).
#
# Runs execute in order against the same state, so each run starts from
# the state the previous run left behind. Values are compared with the
# outputs of earlier runs via run.<name>.<output>.
#
# AC7 (reject rotate + swap in one plan) is enforced outside Terraform by
# scripts/plan-guard.sh and covered by tests/plan_guard_test.sh.

variables {
  active_slot   = "a"
  slot_versions = { a = 0, b = 0 }
}

# AC1: initial apply creates two different passwords.
run "create" {
  assert {
    condition     = output.active_password != output.backup_password
    error_message = "Active and backup passwords must differ."
  }

  assert {
    condition     = length(output.active_password) == 32 && length(output.backup_password) == 32
    error_message = "Passwords must use the default length of 32."
  }

  assert {
    condition     = output.active_slot == "a" && output.backup_slot == "b"
    error_message = "Slot a must be active and slot b the backup by default."
  }
}

# AC2: same inputs again -> nothing is regenerated.
run "idempotent" {
  assert {
    condition     = output.active_password == run.create.active_password
    error_message = "Re-applying unchanged inputs must not change the active password."
  }

  assert {
    condition     = output.backup_password == run.create.backup_password
    error_message = "Re-applying unchanged inputs must not change the backup password."
  }
}

# AC3: bump the backup slot (b) -> only the backup changes.
run "rotate_backup" {
  variables {
    slot_versions = { a = 0, b = 1 }
  }

  assert {
    condition     = output.active_password == run.create.active_password
    error_message = "Rotating the backup must not change the active password."
  }

  assert {
    condition     = output.backup_password != run.create.backup_password
    error_message = "Rotating the backup must regenerate the backup password."
  }
}

# AC4 + AC5: swap after a rotation -> the fresh backup becomes active and
# the old active becomes the backup; nothing is regenerated.
run "swap" {
  variables {
    active_slot   = "b"
    slot_versions = { a = 0, b = 1 }
  }

  assert {
    condition     = output.active_password == run.rotate_backup.backup_password
    error_message = "After a swap, the previous backup must be the active password."
  }

  assert {
    condition     = output.backup_password == run.rotate_backup.active_password
    error_message = "After a swap, the previous active must be the backup password."
  }

  assert {
    condition     = output.active_slot == "b" && output.backup_slot == "a"
    error_message = "After a swap, slot b must be active."
  }
}

# AC2 after a swap: the swapped state is stable.
run "swap_idempotent" {
  variables {
    active_slot   = "b"
    slot_versions = { a = 0, b = 1 }
  }

  assert {
    condition     = output.active_password == run.swap.active_password && output.backup_password == run.swap.backup_password
    error_message = "Re-applying the swapped state must not change any password."
  }
}

# AC6: rotation after a swap targets the new backup slot (a), not the
# slot that was rotated last time.
run "rotate_after_swap" {
  variables {
    active_slot   = "b"
    slot_versions = { a = 1, b = 1 }
  }

  assert {
    condition     = output.active_password == run.swap.active_password
    error_message = "Rotating after a swap must not change the active password."
  }

  assert {
    condition     = output.backup_password != run.swap.backup_password
    error_message = "Rotating after a swap must regenerate the new backup (slot a)."
  }
}

# Swap back: the full cycle returns to slot a without regenerating.
run "swap_back" {
  variables {
    active_slot   = "a"
    slot_versions = { a = 1, b = 1 }
  }

  assert {
    condition     = output.active_password == run.rotate_after_swap.backup_password
    error_message = "Swapping back must promote the freshly rotated slot a."
  }

  assert {
    condition     = output.backup_password == run.rotate_after_swap.active_password
    error_message = "Swapping back must demote slot b without regenerating it."
  }
}

# Input validation.
run "reject_unknown_slot" {
  command = plan

  variables {
    active_slot = "c"
  }

  expect_failures = [var.active_slot]
}

run "reject_incomplete_versions" {
  command = plan

  variables {
    slot_versions = { a = 0 }
  }

  expect_failures = [var.slot_versions]
}

run "reject_negative_version" {
  command = plan

  variables {
    slot_versions = { a = 0, b = -1 }
  }

  expect_failures = [var.slot_versions]
}
