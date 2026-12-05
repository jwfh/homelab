resource "kubernetes_config_map" "syslog_ng" {
  metadata {
    name      = "syslog-ng-config"
    namespace = var.namespace
  }

  data = {
    "syslog-ng.conf" = local.syslog_ng_conf
  }
}

resource "kubernetes_stateful_set" "archive" {
  metadata {
    name      = "syslog-archive"
    namespace = var.namespace
    labels = {
      app       = "syslog-archive"
      component = "archive"
    }
  }

  spec {
    service_name = "syslog-archive"
    replicas     = 1

    selector {
      match_labels = {
        app       = "syslog-archive"
        component = "archive"
      }
    }

    template {
      metadata {
        labels = {
          app       = "syslog-archive"
          component = "archive"
        }
        annotations = {
          "checksum/config" = sha256(local.syslog_ng_conf)
        }
      }

      spec {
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
          name  = "syslog-ng"
          image = "balabit/syslog-ng:${var.syslog_ng_image_tag}"

          command = ["/usr/sbin/syslog-ng"]
          args = [
            "-F",
            "--no-caps",
            "-f", "/config/syslog-ng.conf",
            "--persist-file=/tmp/syslog-ng.persist",
            "--pidfile=/tmp/syslog-ng.pid",
            "--control=/tmp/syslog-ng.ctl",
          ]

          security_context {
            run_as_user                = var.archive_run_as_user
            run_as_group               = var.archive_run_as_user
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          port {
            container_port = 5514
            protocol       = "TCP"
            name           = "syslog-tcp"
          }

          port {
            container_port = 5514
            protocol       = "UDP"
            name           = "syslog-udp"
          }

          volume_mount {
            name       = "archive"
            mount_path = "/archive"
          }

          volume_mount {
            name       = "config"
            mount_path = "/config"
            read_only  = true
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          resources {
            requests = {
              cpu    = "100m"
              memory = "128Mi"
            }
            limits = {
              cpu    = "1000m"
              memory = "512Mi"
            }
          }

          liveness_probe {
            tcp_socket {
              port = 5514
            }
            initial_delay_seconds = 15
            period_seconds        = 15
            timeout_seconds       = 5
            failure_threshold     = 4
          }

          readiness_probe {
            tcp_socket {
              port = 5514
            }
            initial_delay_seconds = 5
            period_seconds        = 10
            timeout_seconds       = 5
            failure_threshold     = 3
          }
        }

        volume {
          name = "archive"
          persistent_volume_claim {
            claim_name = var.archive_pvc_name
          }
        }

        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map.syslog_ng.metadata[0].name
          }
        }

        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
}

# Raw syslog from the firewalls and proxies. Local keeps the sender's IP, so
# senders must target the node that runs the pod (10.174.12.176).
resource "kubernetes_service" "archive" {
  metadata {
    name      = "syslog-archive"
    namespace = var.namespace
    labels = {
      app = "syslog-archive"
    }
  }

  spec {
    type                    = "NodePort"
    external_traffic_policy = "Local"

    selector = {
      app       = "syslog-archive"
      component = "archive"
    }

    port {
      name        = "syslog-tcp"
      protocol    = "TCP"
      port        = 5514
      target_port = 5514
      node_port   = var.archive_node_port
    }

    port {
      name        = "syslog-udp"
      protocol    = "UDP"
      port        = 5514
      target_port = 5514
      node_port   = var.archive_node_port
    }
  }
}

# Compress archive files once they are no longer being appended to.
resource "kubernetes_cron_job_v1" "compress" {
  metadata {
    name      = "archive-compress"
    namespace = var.namespace
  }

  spec {
    schedule                      = "0 3 * * *"
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 2
    failed_jobs_history_limit     = 3

    job_template {
      metadata {}

      spec {
        backoff_limit = 1

        template {
          metadata {}

          spec {
            restart_policy = "Never"

            security_context {
              run_as_non_root = true
              seccomp_profile {
                type = "RuntimeDefault"
              }
            }

            container {
              name  = "compress"
              image = "busybox:1.37"

              command = [
                "sh", "-c",
                "find /archive -type f -name '*.log' -mmin +1500 -exec gzip {} +",
              ]

              security_context {
                run_as_user                = var.archive_run_as_user
                run_as_group               = var.archive_run_as_user
                allow_privilege_escalation = false
                capabilities {
                  drop = ["ALL"]
                }
              }

              volume_mount {
                name       = "archive"
                mount_path = "/archive"
              }

              resources {
                requests = {
                  cpu    = "10m"
                  memory = "32Mi"
                }
                limits = {
                  cpu    = "500m"
                  memory = "128Mi"
                }
              }
            }

            volume {
              name = "archive"
              persistent_volume_claim {
                claim_name = var.archive_pvc_name
              }
            }
          }
        }
      }
    }
  }
}

# Nightly MongoDB dump (all Graylog configuration). Runs as the archive user
# so it can write to the NFS dataset.
resource "kubernetes_cron_job_v1" "mongodump" {
  metadata {
    name      = "mongodump"
    namespace = var.namespace
  }

  spec {
    schedule                      = "30 3 * * *"
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 2
    failed_jobs_history_limit     = 3

    job_template {
      metadata {}

      spec {
        backoff_limit = 1

        template {
          metadata {}

          spec {
            restart_policy = "Never"

            security_context {
              run_as_non_root = true
              seccomp_profile {
                type = "RuntimeDefault"
              }
            }

            container {
              name  = "mongodump"
              image = "mongo:${var.mongodb_image_tag}"

              command = [
                "sh", "-c",
                "mkdir -p /archive/_mongodb && mongodump --uri \"$MONGO_URI\" --archive=/archive/_mongodb/graylog-$(date +%F).archive.gz --gzip && find /archive/_mongodb -name '*.archive.gz' -mtime +${var.mongodump_keep_days} -delete",
              ]

              security_context {
                run_as_user                = var.archive_run_as_user
                run_as_group               = var.archive_run_as_user
                allow_privilege_escalation = false
                capabilities {
                  drop = ["ALL"]
                }
              }

              env {
                name = "MONGO_URI"
                value_from {
                  secret_key_ref {
                    name = var.mongodb_uri_secret_name
                    key  = "uri"
                  }
                }
              }

              volume_mount {
                name       = "archive"
                mount_path = "/archive"
              }

              resources {
                requests = {
                  cpu    = "50m"
                  memory = "128Mi"
                }
                limits = {
                  cpu    = "1000m"
                  memory = "512Mi"
                }
              }
            }

            volume {
              name = "archive"
              persistent_volume_claim {
                claim_name = var.archive_pvc_name
              }
            }
          }
        }
      }
    }
  }
}
