# Superseded

This spec described Graylog on the k3s cluster (Terraform in `infrastructure/apps/graylog`). The plan changed to a single Debian VM, `atlantis` (`10.174.12.49`), configured by Ansible.

Current implementation and documentation:

- Playbook: `ansible/graylog.yml`
- Role and README: `ansible/roles/graylog/`
- Inventory: group `graylog` in `ansible/inventory/hosts.yml`, host variables in `ansible/inventory/host_variables/10.174.12.49.yml`

The files in this directory are kept for reference. Parts that still apply to the VM design: the source list (OPNsense, FortiGate, HAProxy, Squid), the dual-send raw archive and replay idea, the per-source index budget, and the parsing rules. Everything about Kubernetes, NFS, iSCSI and CHAP no longer applies.
