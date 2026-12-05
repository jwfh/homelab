resource "kubernetes_stateful_set" "graylog" {
  metadata {
    name      = "graylog"
    namespace = var.namespace
    labels = {
      app       = "graylog"
      component = "server"
    }
  }

  spec {
    service_name = "graylog"
    replicas     = 1

    selector {
      match_labels = {
        app       = "graylog"
        component = "server"
      }
    }

    template {
      metadata {
        labels = {
          app       = "graylog"
          component = "server"
        }
      }

      spec {
        # Gives the journal time to flush on shutdown.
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

        # Terraform only orders creation, not readiness. Wait for MongoDB and
        # the Data Node API before starting Graylog.
        init_container {
          name  = "wait-for-dependencies"
          image = "busybox:1.37"

          command = [
            "sh", "-c",
            "until nc -z -w 2 mongodb 27017 && nc -z -w 2 graylog-datanode 8999; do echo waiting for mongodb and datanode; sleep 3; done",
          ]

          security_context {
            run_as_user                = 1100
            run_as_group               = 1100
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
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

        container {
          name  = "graylog"
          image = "graylog/graylog:${var.graylog_image_tag}"

          command = ["/usr/bin/tini", "--", "/docker-entrypoint.sh"]

          security_context {
            run_as_user                = 1100
            run_as_group               = 1100
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          port {
            container_port = 9000
            name           = "http"
          }

          dynamic "port" {
            for_each = local.syslog_ports
            content {
              container_port = port.value.port
              protocol       = port.value.protocol
              name           = port.key
            }
          }

          env {
            name = "POD_IP"
            value_from {
              field_ref {
                field_path = "status.podIP"
              }
            }
          }

          env {
            name  = "GRAYLOG_NODE_ID_FILE"
            value = "/usr/share/graylog/data/data/node-id"
          }

          env {
            name = "GRAYLOG_PASSWORD_SECRET"
            value_from {
              secret_key_ref {
                name = var.secrets_name
                key  = "password-secret"
              }
            }
          }

          env {
            name = "GRAYLOG_ROOT_PASSWORD_SHA2"
            value_from {
              secret_key_ref {
                name = var.secrets_name
                key  = "root-password-sha2"
              }
            }
          }

          env {
            name = "GRAYLOG_MONGODB_URI"
            value_from {
              secret_key_ref {
                name = var.mongodb_uri_secret_name
                key  = "uri"
              }
            }
          }

          env {
            name  = "GRAYLOG_ROOT_TIMEZONE"
            value = local.timezone
          }

          env {
            name  = "GRAYLOG_HTTP_BIND_ADDRESS"
            value = "0.0.0.0:9000"
          }

          env {
            name  = "GRAYLOG_HTTP_EXTERNAL_URI"
            value = "https://${local.domain_name}/"
          }

          env {
            name  = "GRAYLOG_HTTP_PUBLISH_URI"
            value = "http://$(POD_IP):9000/"
          }

          env {
            name  = "GRAYLOG_TRUSTED_PROXIES"
            value = var.trusted_proxies
          }

          # Skip the preflight web UI; Data Node certificates are handled by Graylog's internal CA.
          env {
            name  = "GRAYLOG_SELFSIGNED_STARTUP"
            value = "true"
          }

          env {
            name  = "GRAYLOG_SERVER_JAVA_OPTS"
            value = var.graylog_java_opts
          }

          env {
            name  = "GRAYLOG_MESSAGE_JOURNAL_MAX_SIZE"
            value = var.journal_max_size
          }

          env {
            name  = "GRAYLOG_UDP_RECVBUFFER_SIZES"
            value = "1048576"
          }

          volume_mount {
            name       = "ssd"
            mount_path = "/usr/share/graylog/data"
            sub_path   = "graylog"
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          resources {
            requests = {
              cpu    = "1000m"
              memory = "2Gi"
            }
            limits = {
              cpu    = "4000m"
              memory = "3Gi"
            }
          }

          startup_probe {
            http_get {
              path = "/api/system/lbstatus"
              port = 9000
            }
            period_seconds    = 10
            failure_threshold = 60
          }

          liveness_probe {
            http_get {
              path = "/api/system/lbstatus"
              port = 9000
            }
            period_seconds    = 10
            timeout_seconds   = 5
            failure_threshold = 6
          }

          readiness_probe {
            http_get {
              path = "/api/system/lbstatus"
              port = 9000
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
      }
    }
  }

  timeouts {
    create = "15m"
    update = "15m"
  }

  depends_on = [kubernetes_stateful_set.datanode]
}
