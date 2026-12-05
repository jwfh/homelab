variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace"
  type        = string
}

variable "secrets_name" {
  description = "Name of the Secret holding the MongoDB passwords (from the namespace module)"
  type        = string
}

variable "ssd_pvc_name" {
  description = "Name of the shared SSD PVC. MongoDB uses subPath 'mongodb'."
  type        = string
}

variable "mongodb_image_tag" {
  description = "MongoDB image tag. Graylog 7 needs MongoDB 7.0 or later."
  type        = string
  default     = "7.0.25"
}
