output "archive_service_name" {
  description = "Name of the raw syslog archive Service"
  value       = kubernetes_service.archive.metadata[0].name
}

output "archive_node_port" {
  description = "Node port (TCP and UDP) for raw syslog"
  value       = var.archive_node_port
}
