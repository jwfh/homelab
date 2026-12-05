output "ssd_pvc_name" {
  description = "Name of the shared SSD (iSCSI) PVC"
  value       = kubernetes_persistent_volume_claim.ssd.metadata[0].name
}

output "archive_pvc_name" {
  description = "Name of the archive (NFS) PVC"
  value       = kubernetes_persistent_volume_claim.archive.metadata[0].name
}

output "volume_init_job_name" {
  description = "Name of the one-shot job that prepares the SSD volume"
  value       = kubernetes_job.volume_init.metadata[0].name
}
