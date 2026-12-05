locals {
  config = local.local_config != null ? local.local_config : module.configuration[0].configuration

  # NFS (raw log archive)
  nfs_server       = local.config.nfs.server
  nfs_archive_path = local.config.nfs.archive_path

  # iSCSI (SSD volume for Data Node, MongoDB and Graylog journal)
  iscsi_portal        = local.config.iscsi.portal
  iscsi_iqn           = local.config.iscsi.iqn
  iscsi_lun           = local.config.iscsi.lun
  iscsi_fs_type       = try(local.config.iscsi.fs_type, "ext4")
  iscsi_chap_username = local.config.iscsi.chap_username
  iscsi_chap_secret   = local.config.iscsi.chap_secret

  ssd_pv_name = "${var.namespace}-ssd-pv"
}
