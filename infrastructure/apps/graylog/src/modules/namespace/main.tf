resource "kubernetes_namespace" "graylog" {
  metadata {
    name = local.kubernetes_namespace
    labels = {
      name        = local.kubernetes_namespace
      environment = var.environment
      app         = "graylog"
      managed-by  = "terraform"
    }
  }
}

resource "kubernetes_secret" "app_secrets" {
  metadata {
    name      = "graylog-secrets"
    namespace = kubernetes_namespace.graylog.metadata[0].name
  }

  data = {
    password-secret          = local.password_secret
    root-password-sha2       = local.root_password_sha2
    mongodb-root-password    = local.mongodb_root_password
    mongodb-graylog-password = local.mongodb_graylog_password
  }
}
