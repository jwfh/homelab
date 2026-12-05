variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace"
  type        = string
}

variable "secrets_name" {
  description = "Name of the Secret holding password-secret and root-password-sha2 (from the namespace module)"
  type        = string
}

variable "ssd_pvc_name" {
  description = "Name of the shared SSD PVC. Data Node uses subPath 'datanode', Graylog uses subPath 'graylog'."
  type        = string
}

variable "mongodb_uri_secret_name" {
  description = "Name of the Secret holding the MongoDB connection URI (key: uri)"
  type        = string
}

variable "graylog_image_tag" {
  description = "Graylog Open image tag"
  type        = string
  default     = "7.2.3"
}

variable "datanode_image_tag" {
  description = "Graylog Data Node image tag. Keep on the same minor version as Graylog."
  type        = string
  default     = "7.2.3"
}

variable "datanode_sysctl_init" {
  description = "Run a privileged init container that sets vm.max_map_count=262144 on the node. Disable if you set it on the host."
  type        = bool
  default     = true
}

variable "datanode_heap" {
  description = "OpenSearch heap size inside the Data Node"
  type        = string
  default     = "3g"
}

variable "graylog_java_opts" {
  description = "JVM options for the Graylog server"
  type        = string
  default     = "-Xms1g -Xmx1g"
}

variable "journal_max_size" {
  description = "Maximum size of the Graylog message journal"
  type        = string
  default     = "2gb"
}

variable "trusted_proxies" {
  description = "Comma-separated CIDRs Graylog trusts for X-Forwarded-For (cluster pod network where Traefik runs)"
  type        = string
  default     = "172.20.0.0/18,127.0.0.1/32"
}

variable "datanode_watermarks" {
  description = "OpenSearch disk watermarks (low, high, flood_stage) written to the Data Node override file"
  type = object({
    low         = string
    high        = string
    flood_stage = string
  })
  default = {
    low         = "90%"
    high        = "93%"
    flood_stage = "96%"
  }
}

variable "syslog_inputs" {
  description = "Syslog inputs exposed on the node. Each gets TCP and UDP on container port 'port' and node port 'node_port'. Create the matching inputs in the Graylog UI."
  type = map(object({
    port      = number
    node_port = number
  }))
  default = {
    opnsense  = { port = 1514, node_port = 31514 }
    fortigate = { port = 1515, node_port = 31515 }
    haproxy   = { port = 1516, node_port = 31516 }
    squid     = { port = 1517, node_port = 31517 }
  }
}
