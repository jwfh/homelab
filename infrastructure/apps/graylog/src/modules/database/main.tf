# Connection string shared by Graylog, the Data Node and the mongodump job.
# Held in a Secret so it never appears in a pod spec.
resource "kubernetes_secret" "mongodb_uri" {
  metadata {
    name      = "graylog-mongodb-uri"
    namespace = var.namespace
  }

  data = {
    uri = local.mongodb_uri
  }
}

# Creates the graylog application user on first start (empty data dir only).
resource "kubernetes_config_map" "mongodb_init" {
  metadata {
    name      = "mongodb-init"
    namespace = var.namespace
  }

  data = {
    "10-graylog-user.js" = <<-EOT
      db.getSiblingDB("${local.db_name}").createUser({
        user: "${local.db_user}",
        pwd: process.env.MONGO_GRAYLOG_PASSWORD,
        roles: [{ role: "dbOwner", db: "${local.db_name}" }]
      });
    EOT
  }
}

resource "kubernetes_stateful_set" "mongodb" {
  metadata {
    name      = "mongodb"
    namespace = var.namespace
    labels = {
      app       = "mongodb"
      component = "database"
    }
  }

  spec {
    service_name = "mongodb"
    replicas     = 1

    selector {
      match_labels = {
        app       = "mongodb"
        component = "database"
      }
    }

    template {
      metadata {
        labels = {
          app       = "mongodb"
          component = "database"
        }
      }

      spec {
        # Keep workloads off the control plane, like the other apps.
        affinity {
          node_affinity {
            required_during_scheduling_ignored_during_execution {
              node_selector_term {
                match_expressions {
                  key      = "node-role.kubernetes.io/control-plane"
                  operator = "DoesNotExist"
                }
              }
            }
          }
        }

        security_context {
          run_as_non_root = true
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "mongodb"
          image = "mongo:${var.mongodb_image_tag}"

          args = ["--bind_ip_all", "--wiredTigerCacheSizeGB=1"]

          security_context {
            run_as_user                = 999
            run_as_group               = 999
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          port {
            container_port = 27017
            name           = "mongodb"
          }

          env {
            name  = "HOME"
            value = "/tmp"
          }

          env {
            name  = "MONGO_INITDB_ROOT_USERNAME"
            value = "root"
          }

          env {
            name = "MONGO_INITDB_ROOT_PASSWORD"
            value_from {
              secret_key_ref {
                name = var.secrets_name
                key  = "mongodb-root-password"
              }
            }
          }

          env {
            name = "MONGO_GRAYLOG_PASSWORD"
            value_from {
              secret_key_ref {
                name = var.secrets_name
                key  = "mongodb-graylog-password"
              }
            }
          }

          volume_mount {
            name       = "ssd"
            mount_path = "/data/db"
            sub_path   = "mongodb"
          }

          volume_mount {
            name       = "configdb"
            mount_path = "/data/configdb"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          volume_mount {
            name       = "init"
            mount_path = "/docker-entrypoint-initdb.d"
            read_only  = true
          }

          resources {
            requests = {
              cpu    = "250m"
              memory = "1Gi"
            }
            limits = {
              cpu    = "2000m"
              memory = "2Gi"
            }
          }

          liveness_probe {
            exec {
              command = ["sh", "-c", "mongosh --quiet --eval 'db.adminCommand(\"ping\").ok' | grep -q 1"]
            }
            initial_delay_seconds = 60
            period_seconds        = 15
            timeout_seconds       = 10
            failure_threshold     = 4
          }

          readiness_probe {
            exec {
              command = ["sh", "-c", "mongosh --quiet --eval 'db.adminCommand(\"ping\").ok' | grep -q 1"]
            }
            initial_delay_seconds = 15
            period_seconds        = 10
            timeout_seconds       = 10
            failure_threshold     = 6
          }
        }

        volume {
          name = "ssd"
          persistent_volume_claim {
            claim_name = var.ssd_pvc_name
          }
        }

        volume {
          name = "configdb"
          empty_dir {}
        }

        volume {
          name = "tmp"
          empty_dir {}
        }

        volume {
          name = "init"
          config_map {
            name = kubernetes_config_map.mongodb_init.metadata[0].name
          }
        }
      }
    }
  }
}

resource "kubernetes_service" "mongodb" {
  metadata {
    name      = "mongodb"
    namespace = var.namespace
    labels = {
      app       = "mongodb"
      component = "database"
    }
  }

  spec {
    selector = {
      app       = "mongodb"
      component = "database"
    }

    port {
      name        = "mongodb"
      port        = 27017
      target_port = 27017
      protocol    = "TCP"
    }

    type = "ClusterIP"
  }
}
