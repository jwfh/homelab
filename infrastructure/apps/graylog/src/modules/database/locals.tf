locals {
  config = local.local_config != null ? local.local_config : module.configuration[0].configuration

  mongodb_graylog_password = local.config.app.mongodb_graylog_password

  db_name = "graylog"
  db_user = "graylog"

  # Same URI is used by Graylog, the Data Node and the mongodump CronJob.
  mongodb_uri = "mongodb://${local.db_user}:${urlencode(local.mongodb_graylog_password)}@mongodb:27017/${local.db_name}?authSource=${local.db_name}"
}
