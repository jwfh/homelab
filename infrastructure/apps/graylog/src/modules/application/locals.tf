locals {
  config = local.local_config != null ? local.local_config : module.configuration[0].configuration

  domain_name = local.config.app.domain_name
  timezone    = try(local.config.app.timezone, "UTC")

  # One TCP and one UDP entry per syslog input, used for container ports and the Service.
  syslog_ports = merge([
    for name, p in var.syslog_inputs : {
      "${name}-tcp" = { protocol = "TCP", port = p.port, node_port = p.node_port }
      "${name}-udp" = { protocol = "UDP", port = p.port, node_port = p.node_port }
    }
  ]...)

  datanode_overrides = join("\n", [
    "cluster.routing.allocation.disk.watermark.low = ${var.datanode_watermarks.low}",
    "cluster.routing.allocation.disk.watermark.high = ${var.datanode_watermarks.high}",
    "cluster.routing.allocation.disk.watermark.flood_stage = ${var.datanode_watermarks.flood_stage}",
    "",
  ])
}
