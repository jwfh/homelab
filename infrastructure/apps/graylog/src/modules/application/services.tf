# Web UI and API (target of the Ingress)
resource "kubernetes_service" "graylog" {
  metadata {
    name      = "graylog"
    namespace = var.namespace
    labels = {
      app = "graylog"
    }
  }

  spec {
    selector = {
      app       = "graylog"
      component = "server"
    }

    port {
      name        = "http"
      port        = 9000
      target_port = 9000
      protocol    = "TCP"
    }

    type = "ClusterIP"
  }
}

# Stable per-pod DNS for the Data Node. Not-ready addresses are published so
# the node can find itself while starting.
resource "kubernetes_service" "datanode" {
  metadata {
    name      = "graylog-datanode"
    namespace = var.namespace
    labels = {
      app = "graylog-datanode"
    }
  }

  spec {
    selector = {
      app       = "graylog-datanode"
      component = "search"
    }

    cluster_ip                  = "None"
    publish_not_ready_addresses = true

    port {
      name        = "api"
      port        = 8999
      target_port = 8999
      protocol    = "TCP"
    }

    port {
      name        = "opensearch"
      port        = 9200
      target_port = 9200
      protocol    = "TCP"
    }

    port {
      name        = "transport"
      port        = 9300
      target_port = 9300
      protocol    = "TCP"
    }
  }
}

# Syslog from the firewalls and proxies. Local keeps the sender's IP.
# Firewalls must target the node that runs the pod (10.174.12.176).
resource "kubernetes_service" "syslog" {
  metadata {
    name      = "graylog-syslog"
    namespace = var.namespace
    labels = {
      app = "graylog"
    }
  }

  spec {
    type                    = "NodePort"
    external_traffic_policy = "Local"

    selector = {
      app       = "graylog"
      component = "server"
    }

    dynamic "port" {
      for_each = local.syslog_ports
      content {
        name        = port.key
        protocol    = port.value.protocol
        port        = port.value.port
        target_port = port.value.port
        node_port   = port.value.node_port
      }
    }
  }
}
