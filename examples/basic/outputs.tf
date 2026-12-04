output "active_password" {
  value     = module.passwords.active_password
  sensitive = true
}

output "backup_password" {
  value     = module.passwords.backup_password
  sensitive = true
}

output "active_slot" {
  value = module.passwords.active_slot
}

output "backup_slot" {
  value = module.passwords.backup_slot
}

output "slot_versions" {
  value = module.passwords.slot_versions
}
