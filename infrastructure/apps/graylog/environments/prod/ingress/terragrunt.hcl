# Ingress - uses shared cluster Traefik
include "root" {
  path = find_in_parent_folders()
}

terraform {
  source = "../../../../..//apps/graylog/src/modules/ingress"
}

dependency "namespace" {
  config_path = "../namespace"

  mock_outputs = {
    namespace = "placeholder-namespace"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan"]
}

inputs = {
  environment = "prod"
  namespace   = dependency.namespace.outputs.namespace
}
