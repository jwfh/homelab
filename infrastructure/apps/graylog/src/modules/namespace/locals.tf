locals {
  config = local.local_config != null ? local.local_config : module.configuration[0].configuration

  kubernetes_namespace = "${var.environment}-graylog"

  password_secret          = local.config.app.password_secret
  root_password_sha2       = local.config.app.root_password_sha2
  mongodb_root_password    = local.config.app.mongodb_root_password
  mongodb_graylog_password = local.config.app.mongodb_graylog_password
}
