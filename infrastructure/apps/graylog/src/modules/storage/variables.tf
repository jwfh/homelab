variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace"
  type        = string
}

variable "ssd_storage_size" {
  description = "Capacity of the iSCSI PV. Keep equal to or below the zvol size."
  type        = string
  default     = "128Gi"
}

variable "archive_storage_size" {
  description = "Capacity of the NFS archive PV"
  type        = string
  default     = "200Gi"
}

variable "nfs_mount_options" {
  description = "Mount options for the NFS archive PV"
  type        = list(string)
  default     = ["nfsvers=4.1", "hard", "noatime"]
}

variable "volume_init_image" {
  description = "Image for the one-shot job that creates directories on the SSD volume"
  type        = string
  default     = "busybox:1.37"
}
