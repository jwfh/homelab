# Disk watermark overrides for the Data Node (OpenSearch). The default 85% low
# watermark would block index creation well before the 100 GiB of index
# ceilings are reached on the shared 128 GiB SSD volume.
resource "kubernetes_config_map" "datanode_overrides" {
  metadata {
    name      = "datanode-overrides"
    namespace = var.namespace
  }

  data = {
    "overrides.conf" = local.datanode_overrides
  }
}

resource "kubernetes_stateful_set" "datanode" {
  metadata {
    name      = "graylog-datanode"
    namespace = var.namespace
    labels = {
      app       = "graylog-datanode"
      component = "search"
    }
  }

  spec {
    service_name = "graylog-datanode"
    replicas     = 1

    selector {
      match_labels = {
        app       = "graylog-datanode"
        component = "search"
      }
    }

    template {
      metadata {
        labels = {
          app       = "graylog-datanode"
          component = "search"
        }
        annotations = {
          # Roll the pod when the override file changes.
          "checksum/overrides" = sha256(local.datanode_overrides)
        }
      }

      spec {
        termination_grace_period_seconds = 120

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

        # OpenSearch needs vm.max_map_count >= 262144 on the node. This is the
        # only privileged container in the app.
        dynamic "init_container" {
          for_each = var.datanode_sysctl_init ? [1] : []
          content {
            name    = "sysctl"
            image   = "busybox:1.37"
            command = ["sysctl", "-w", "vm.max_map_count=262144"]

            security_context {
              privileged  = true
              run_as_user = 0
            }

            resources {
              requests = {
                cpu    = "10m"
                memory = "16Mi"
              }
              limits = {
                cpu    = "100m"
                memory = "64Mi"
              }
            }
          }
        }

        container {
          name  = "datanode"
          image = "graylog/graylog-datanode:${var.datanode_image_tag}"

          security_context {
            run_as_user                = 999
            run_as_group               = 999
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
              add  = ["CHOWN", "DAC_OVERRIDE", "FOWNER", "SETUID", "SETGID"]
            }
          }

          port {
            container_port = 8999
            name           = "api"
          }

          port {
            container_port = 9200
            name           = "opensearch"
          }

          port {
            container_port = 9300
            name           = "transport"
          }

          env {
            name = "POD_NAME"
            value_from {
              field_ref {
                field_path = "metadata.name"
              }
            }
          }

          env {
            name  = "GRAYLOG_DATANODE_NODE_NAME"
            value = "$(POD_NAME).graylog-datanode.${var.namespace}.svc.cluster.local"
          }

          env {
            name  = "GRAYLOG_DATANODE_NODE_ID_FILE"
            value = "/var/lib/graylog-datanode/node-id"
          }

          env {
            name = "GRAYLOG_DATANODE_PASSWORD_SECRET"
            value_from {
              secret_key_ref {
                name = var.secrets_name
                key  = "password-secret"
              }
            }
          }

          env {
            name = "GRAYLOG_DATANODE_MONGODB_URI"
            value_from {
              secret_key_ref {
                name = var.mongodb_uri_secret_name
                key  = "uri"
              }
            }
          }

          env {
            name  = "GRAYLOG_DATANODE_OPENSEARCH_HEAP"
            value = var.datanode_heap
          }

          env {
            name  = "GRAYLOG_DATANODE_OPENSEARCH_CONFIGURATION_OVERRIDES_FILE"
            value = "/etc/graylog/datanode/overrides.conf"
          }

          env {
            name  = "JAVA_OPTS"
            value = "-Xms1g -Xmx1g"
          }

          volume_mount {
            name       = "ssd"
            mount_path = "/var/lib/graylog-datanode"
            sub_path   = "datanode"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          volume_mount {
            name       = "overrides"
            mount_path = "/etc/graylog/datanode/overrides.conf"
            sub_path   = "overrides.conf"
            read_only  = true
          }

          resources {
            requests = {
              cpu    = "500m"
              memory = "4Gi"
            }
            limits = {
              cpu    = "2000m"
              memory = "7Gi"
            }
          }

          startup_probe {
            tcp_socket {
              port = 8999
            }
            period_seconds    = 10
            failure_threshold = 60
          }

          liveness_probe {
            tcp_socket {
              port = 8999
            }
            period_seconds    = 10
            timeout_seconds   = 5
            failure_threshold = 6
          }

          readiness_probe {
            tcp_socket {
              port = 8999
            }
            period_seconds    = 10
            timeout_seconds   = 5
            failure_threshold = 6
          }
        }

        volume {
          name = "ssd"
          persistent_volume_claim {
            claim_name = var.ssd_pvc_name
          }
        }

        volume {
          name = "tmp"
          empty_dir {}
        }

        volume {
          name = "overrides"
          config_map {
            name = kubernetes_config_map.datanode_overrides.metadata[0].name
          }
        }
      }
    }
  }

  # The Data Node can take several minutes to start on first boot.
  timeouts {
    create = "15m"
    update = "15m"
  }
}
