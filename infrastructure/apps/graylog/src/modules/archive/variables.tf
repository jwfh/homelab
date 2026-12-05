variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace"
  type        = string
}

variable "archive_pvc_name" {
  description = "Name of the NFS archive PVC"
  type        = string
}

variable "mongodb_uri_secret_name" {
  description = "Name of the Secret holding the MongoDB connection URI (key: uri). Used by the mongodump job."
  type        = string
}

variable "syslog_ng_image_tag" {
  description = "balabit/syslog-ng image tag"
  type        = string
  default     = "4.13.0"
}

variable "mongodb_image_tag" {
  description = "MongoDB image tag used by the mongodump job (match the server)"
  type        = string
  default     = "7.0.25"
}

variable "archive_run_as_user" {
  description = "UID/GID for syslog-ng and the archive jobs. The NFS archive dataset must be owned by this ID."
  type        = number
  default     = 10001
}

variable "archive_node_port" {
  description = "Node port (TCP and UDP) the firewalls and proxies send raw syslog to"
  type        = number
  default     = 31520
}

variable "mongodump_keep_days" {
  description = "How many days of mongodump files to keep"
  type        = number
  default     = 14
}
