variable "active_slot" {
  description = <<-EOT
    Physical slot ("a" or "b") that holds the active password. The other
    slot holds the backup. Flip this value to swap active and backup.
  EOT
  type        = string
  default     = "a"
  nullable    = false

  validation {
    condition     = contains(["a", "b"], var.active_slot)
    error_message = "active_slot must be \"a\" or \"b\"."
  }
}

variable "slot_versions" {
  description = <<-EOT
    Generation number of the password stored in each slot. A slot's password
    is regenerated only when its version changes. To rotate the backup
    password, increment the version of the backup slot (see the
    `backup_slot` output). Never change the active slot's version unless you
    intend to replace the active password.
  EOT
  type        = map(number)
  default     = { a = 0, b = 0 }
  nullable    = false

  validation {
    condition     = join(",", sort(keys(var.slot_versions))) == "a,b"
    error_message = "slot_versions must have exactly the keys \"a\" and \"b\"."
  }

  validation {
    condition     = alltrue([for v in values(var.slot_versions) : v >= 0 && floor(v) == v])
    error_message = "slot_versions values must be non-negative integers."
  }
}

variable "length" {
  description = "Length of each generated password. Changing it regenerates both passwords."
  type        = number
  default     = 32
  nullable    = false

  validation {
    condition     = var.length >= 16 && floor(var.length) == var.length
    error_message = "length must be an integer >= 16."
  }
}

variable "special" {
  description = "Include special characters. Changing it regenerates both passwords."
  type        = bool
  default     = true
  nullable    = false
}

variable "override_special" {
  description = "Custom set of special characters, e.g. to fit a target system's rules. null keeps the provider default. Changing it regenerates both passwords."
  type        = string
  default     = null
}
