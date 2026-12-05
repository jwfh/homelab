# Raw log archive (syslog-ng) and its CronJobs
include "root" {
  path = find_in_parent_folders()
}

terraform {
  source = "../../../../..//apps/graylog/src/modules/archive"
}

dependency "namespace" {
  config_path = "../namespace"

  mock_outputs = {
    namespace = "placeholder-namespace"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan"]
}

dependency "storage" {
  config_path = "../storage"

  mock_outputs = {
    archive_pvc_name = "placeholder-archive-pvc"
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
  archive_pvc_name        = dependency.storage.outputs.archive_pvc_name
  mongodb_uri_secret_name = dependency.database.outputs.mongodb_uri_secret_name
}
