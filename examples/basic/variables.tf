variable "active_slot" {
  description = "Physical slot holding the active password (\"a\" or \"b\")."
  type        = string
}

variable "slot_versions" {
  description = "Generation number per slot; bump the backup slot to rotate it."
  type        = map(number)
}
