# Graylog server and Data Node
include "root" {
  path = find_in_parent_folders()
}

terraform {
  source = "../../../../..//apps/graylog/src/modules/application"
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

dependency "database" {
  config_path = "../database"

  mock_outputs = {
    mongodb_uri_secret_name = "placeholder-mongodb-uri"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan"]
}

inputs = {
  environment             = "prod"
  namespace               = dependency.namespace.outputs.namespace
  secrets_name            = dependency.namespace.outputs.secrets_name
  ssd_pvc_name            = dependency.storage.outputs.ssd_pvc_name
  mongodb_uri_secret_name = dependency.database.outputs.mongodb_uri_secret_name

  graylog_image_tag  = "7.2.3"
  datanode_image_tag = "7.2.3"
}
