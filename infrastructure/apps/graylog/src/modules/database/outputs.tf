output "mongodb_uri_secret_name" {
  description = "Name of the Secret holding the MongoDB connection URI (key: uri)"
  value       = kubernetes_secret.mongodb_uri.metadata[0].name
}

output "mongodb_service_name" {
  description = "Name of the MongoDB Service"
  value       = kubernetes_service.mongodb.metadata[0].name
}
