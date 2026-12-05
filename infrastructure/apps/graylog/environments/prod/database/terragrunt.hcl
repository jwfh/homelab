# MongoDB
include "root" {
  path = find_in_parent_folders()
}

terraform {
  source = "../../../../..//apps/graylog/src/modules/database"
}

dependency "namespace" {
  config_path = "../namespace"

  mock_outputs = {
    namespace    = "placeholder-namespace"
    secrets_name = "placeholder-secrets"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan"]
}

dependency "storage" {
  config_path = "../storage"

  mock_outputs = {
    ssd_pvc_name = "placeholder-ssd-pvc"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan"]
}

inputs = {
  environment  = "prod"
  namespace    = dependency.namespace.outputs.namespace
  secrets_name = dependency.namespace.outputs.secrets_name
  ssd_pvc_name = dependency.storage.outputs.ssd_pvc_name
}
