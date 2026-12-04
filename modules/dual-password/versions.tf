terraform {
  # 1.6+ is required for `terraform test` with `run.<name>` references.
  required_version = ">= 1.6.0"

  required_providers {
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6.0, < 4.0.0"
    }
  }
}
