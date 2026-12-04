# The terraform ruleset is bundled with tflint, so `tflint --init` needs
# no download. The "recommended" preset covers typed and unused
# variables, required_version / required_providers, deprecated syntax
# and pinned module sources.
plugin "terraform" {
  enabled = true
  preset  = "recommended"
}
