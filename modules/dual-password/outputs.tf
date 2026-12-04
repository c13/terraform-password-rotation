output "active_password" {
  description = "The password currently in use."
  value       = random_password.slot[var.active_slot].result
  sensitive   = true
}

output "backup_password" {
  description = "The standby password, ready to be promoted with a swap."
  value       = random_password.slot[local.backup_slot].result
  sensitive   = true
}

output "active_slot" {
  description = "Physical slot (\"a\" or \"b\") holding the active password."
  value       = terraform_data.active_slot.output
}

output "backup_slot" {
  description = "Physical slot holding the backup password. Bump this slot's version to rotate the backup."
  value       = local.backup_slot
}

output "slot_versions" {
  description = "Current generation number of each slot."
  value       = { for k, p in random_password.slot : k => tonumber(p.keepers.version) }
}
