# Storage (iSCSI SSD volume, NFS archive volume, volume init job)
include "root" {
  path = find_in_parent_folders()
}

terraform {
  source = "../../../../..//apps/graylog/src/modules/storage"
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

  ssd_storage_size     = "128Gi"
  archive_storage_size = "200Gi"
}
