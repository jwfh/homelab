output "graylog_service_name" {
  description = "Name of the Graylog web/API Service"
  value       = kubernetes_service.graylog.metadata[0].name
}

output "syslog_node_ports" {
  description = "Node ports for each syslog input (TCP and UDP)"
  value       = { for name, p in var.syslog_inputs : name => p.node_port }
}

output "domain_name" {
  description = "Public host name of the Graylog web UI"
  value       = nonsensitive(local.domain_name)
}
