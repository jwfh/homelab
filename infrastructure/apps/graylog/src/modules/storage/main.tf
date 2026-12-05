# ---------------------------------------------------------------------------
# SSD volume (iSCSI on vite). Shared by the Data Node, MongoDB and Graylog
# pods through separate subPath directories. Created with CHAP, which the
# kubernetes_persistent_volume resource cannot express, so the PV is a raw
# manifest.
# ---------------------------------------------------------------------------

resource "kubernetes_secret" "iscsi_chap" {
  metadata {
    name      = "graylog-iscsi-chap"
    namespace = var.namespace
  }

  type = "kubernetes.io/iscsi-chap"

  data = {
    "node.session.auth.username" = local.iscsi_chap_username
    "node.session.auth.password" = local.iscsi_chap_secret
  }
}

resource "kubernetes_manifest" "ssd_pv" {
  manifest = {
    apiVersion = "v1"
    kind       = "PersistentVolume"
    metadata = {
      name = local.ssd_pv_name
      labels = {
        app       = "graylog"
        type      = "ssd"
        namespace = var.namespace
      }
    }
    spec = {
      capacity = {
        storage = var.ssd_storage_size
      }
      accessModes                   = ["ReadWriteOnce"]
      persistentVolumeReclaimPolicy = "Retain"
      storageClassName              = "iscsi"
      iscsi = {
        targetPortal      = local.iscsi_portal
        iqn               = local.iscsi_iqn
        lun               = local.iscsi_lun
        fsType            = local.iscsi_fs_type
        chapAuthDiscovery = false
        chapAuthSession   = true
        secretRef = {
          name      = kubernetes_secret.iscsi_chap.metadata[0].name
          namespace = var.namespace
        }
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim" "ssd" {
  metadata {
    name      = "graylog-ssd-pvc"
    namespace = var.namespace
    labels = {
      app  = "graylog"
      type = "ssd"
    }
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = "iscsi"

    resources {
      requests = {
        storage = var.ssd_storage_size
      }
    }

    volume_name = local.ssd_pv_name
  }

  depends_on = [kubernetes_manifest.ssd_pv]
}

# One-shot job: create the per-component directories with the owners each
# container expects. The pods set no fsGroup, so nothing re-owns the shared
# volume when they start.
resource "kubernetes_job" "volume_init" {
  metadata {
    name      = "graylog-volume-init"
    namespace = var.namespace
    labels = {
      app = "graylog"
    }
  }

  spec {
    backoff_limit = 2

    template {
      metadata {
        labels = {
          app = "graylog-volume-init"
        }
      }

      spec {
        restart_policy = "Never"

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

        container {
          name  = "init"
          image = var.volume_init_image

          command = [
            "sh", "-c",
            join(" && ", [
              "mkdir -p /vol/datanode /vol/mongodb /vol/graylog/data /vol/graylog/journal",
              "chown -R 999:999 /vol/datanode /vol/mongodb",
              "chown -R 1100:1100 /vol/graylog",
              "chmod 750 /vol/datanode /vol/mongodb /vol/graylog",
              "ls -la /vol",
              "df -h /vol",
            ])
          ]

          security_context {
            run_as_user                = 0
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
              add  = ["CHOWN", "FOWNER", "DAC_OVERRIDE"]
            }
          }

          volume_mount {
            name       = "ssd"
            mount_path = "/vol"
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

        volume {
          name = "ssd"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim.ssd.metadata[0].name
          }
        }
      }
    }
  }

  wait_for_completion = true

  timeouts {
    create = "5m"
    update = "5m"
  }
}

# ---------------------------------------------------------------------------
# Archive volume (NFS on the HDD TrueNAS): raw syslog files and mongodump
# ---------------------------------------------------------------------------

resource "kubernetes_persistent_volume" "archive" {
  metadata {
    name = "${var.namespace}-archive-pv"
    labels = {
      app       = "graylog"
      type      = "archive"
      namespace = var.namespace
    }
  }

  spec {
    capacity = {
      storage = var.archive_storage_size
    }

    access_modes = ["ReadWriteMany"]

    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = "nfs"
    mount_options                    = var.nfs_mount_options

    persistent_volume_source {
      nfs {
        server = local.nfs_server
        path   = local.nfs_archive_path
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim" "archive" {
  metadata {
    name      = "graylog-archive-pvc"
    namespace = var.namespace
    labels = {
      app  = "graylog"
      type = "archive"
    }
  }

  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = "nfs"

    resources {
      requests = {
        storage = var.archive_storage_size
      }
    }

    volume_name = kubernetes_persistent_volume.archive.metadata[0].name
  }
}
