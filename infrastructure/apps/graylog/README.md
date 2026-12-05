# Graylog Kubernetes Deployment

Terraform/Terragrunt infrastructure-as-code for [Graylog](https://graylog.org/) Open on the k3s cluster. It collects syslog from OPNsense, the FortiGate, the HAProxy servers, and Squid, and keeps a replayable raw copy of every message.

The full design, risks, and task list are in `../../.kiro/specs/graylog/` (`requirements.md`, `design.md`, `tasks.md`). This file covers day-to-day use.

## Overview

| Component | Kind | Storage |
| --- | --- | --- |
| MongoDB 7.0 | StatefulSet `mongodb` | SSD volume, subPath `mongodb` |
| Graylog Data Node 7.2 (OpenSearch) | StatefulSet `graylog-datanode` | SSD volume, subPath `datanode` |
| Graylog server 7.2 | StatefulSet `graylog` | SSD volume, subPath `graylog` (journal, node-id) |
| Raw log collector (syslog-ng) | StatefulSet `syslog-archive` | NFS archive volume |
| `archive-compress`, `mongodump` | CronJobs | NFS archive volume |
| Web UI | Ingress `graylog` (Traefik) | n/a |

The SSD volume is one 128 GiB zvol on `vite`, attached over iSCSI with CHAP and shared by the three pods through subPaths. Everything runs on the worker `k8s12-001`.

## Architecture

```
prod-graylog namespace
├── Job graylog-volume-init     creates directories and owners on the SSD volume
├── mongodb-0, graylog-datanode-0, graylog-0     PVC graylog-ssd-pvc (iSCSI, vite)
├── syslog-archive-0                             PVC graylog-archive-pvc (NFS, HDD TrueNAS)
├── CronJobs archive-compress, mongodump
├── Service graylog-syslog   NodePort TCP+UDP 31514 OPNsense, 31515 FortiGate, 31516 HAProxy, 31517 Squid
├── Service syslog-archive   NodePort TCP+UDP 31520 (raw archive)
└── Ingress graylog          https://graylog.jwfh.ca  (HAProxy -> Traefik)
```

Firewalls and proxies send every message twice: to a Graylog input (indexed) and to the archive port (raw). Send to the worker's IP, `10.174.12.176`, not the control plane.

## Prerequisites

1. **TrueNAS iSCSI on `vite`:** zvol, target, extent, LUN 0, portal `10.174.12.125:3260`, CHAP user and secret. Format the LUN once by hand with `mkfs.ext4 -m 0` (see `requirements.md`, prerequisite 2).
2. **`open-iscsi` on `k8s12-001`.**
3. **NFS dataset** `/mnt/pool0/kubernetes/graylog/archive` on the HDD TrueNAS, owned by `10001:10001`.
4. **Configuration** (below).
5. Tools: Terragrunt, OpenTofu >= 1.10.6, `kubectl` with `~/.kube/k3s-config`, AWS CLI with profile `prod-apps-terraform-deployer`.

## Configuration

Settings and secrets come from the SSM parameter `/apps/prod/graylog/configuration` (JSON, SecureString). For development, a file `config.<environment>.json` in this directory is used instead if it exists. It is gitignored. Copy `config.example.json` to start.

```json
{
  "app": { "domain_name": "graylog.jwfh.ca", "timezone": "America/St_Johns",
           "password_secret": "...", "root_password_sha2": "...",
           "mongodb_root_password": "...", "mongodb_graylog_password": "..." },
  "ingress": { "class_name": "traefik" },
  "nfs": { "server": "<HDD TrueNAS>", "archive_path": "/mnt/pool0/kubernetes/graylog/archive" },
  "iscsi": { "portal": "10.174.12.125:3260",
             "iqn": "iqn.2005-10.org.freenas.ctl:graylog-data-volume", "lun": 0, "fs_type": "ext4",
             "chap_username": "...", "chap_secret": "..." }
}
```

Generate secrets from `/dev/urandom`:

```bash
LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 96; echo        # password_secret (never change after first start)
LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32; echo        # database passwords
printf %s 'your-admin-password' | sha256sum | cut -d' ' -f1         # root_password_sha2
```

When the real values are ready, store the JSON in SSM and delete the local file:

```bash
aws ssm put-parameter --name /apps/prod/graylog/configuration --type SecureString \
  --value file://config.prod.json --profile prod-apps-terraform-deployer --region ca-central-1
```

## Deployment

```bash
make ENVIRONMENT=prod all-plan
make ENVIRONMENT=prod all-apply
```

Or module by module, in order: `namespace`, `storage`, `database`, `application`, `archive`, `ingress`:

```bash
make ENVIRONMENT=prod MODULE=storage apply
```

After the first apply, create the inputs, index sets, and streams in the Graylog UI (see `design.md`, "Syslog source configuration"). Log in as `admin` with the plaintext of the password whose SHA-256 is in `root_password_sha2`.

## Syslog inputs

| Source | Graylog input port (container) | Node port | Archive node port |
| --- | --- | --- | --- |
| OPNsense (both units) | 1514 | 31514 | 31520 |
| FortiGate | 1515 | 31515 | 31520 |
| HAProxy (`ratchet`, `arcee`) | 1516 | 31516 | 31520 |
| Squid (`zephyr`) | 1517 | 31517 | 31520 |

Target address for all of them: `10.174.12.176`. Source-side configuration and firewall rules are in `design.md`.

## Archive and replay

Raw messages are written to `/archive/<sender-ip>/<YYYY-MM-DD>.log` on the NFS volume, gzipped after about 25 hours. `mongodump` files are in `/archive/_mongodb/` (14 days kept).

To replay into a rebuilt Graylog:

```bash
for d in 2026-12-01 2026-12-02; do
  kubectl -n prod-graylog exec syslog-archive-0 -- sh -c "zcat -f /archive/10.174.15.253/$d.log* 2>/dev/null"
done | scripts/replay.py 10.174.12.176 31514 --proto tcp --rate 500
```

Replay only into an empty or rebuilt Graylog, to avoid duplicates. `gl2_remote_ip` on replayed messages is the machine running the script.

## Updating

Change `graylog_image_tag` and `datanode_image_tag` together in `environments/prod/application/terragrunt.hcl` (same minor version), take a ZFS snapshot of the zvol, and run `make ENVIRONMENT=prod MODULE=application apply`.

## Destroying

PVs are `Retain`. `make ENVIRONMENT=prod destroy` removes the Kubernetes objects but leaves the data on TrueNAS. Re-applying with the same configuration reattaches it.

## Troubleshooting

```bash
kubectl -n prod-graylog get pods,pvc
kubectl get pv | grep graylog
kubectl -n prod-graylog logs graylog-datanode-0
kubectl -n prod-graylog logs graylog-0
kubectl -n prod-graylog logs job/graylog-volume-init
kubectl -n prod-graylog exec graylog-datanode-0 -- df -h /var/lib/graylog-datanode
```

- Data Node `max virtual memory areas` error: the sysctl init container did not run. Check `datanode_sysctl_init`.
- `graylog-datanode-0` stuck in `ContainerCreating` with an iSCSI error: check CHAP user and secret, the IQN, and that `open-iscsi` is installed on the worker.
- `permission denied` on a data directory: check `graylog-volume-init` ran and the directory owners are `999` (datanode, mongodb) and `1100` (graylog).
- Messages arrive with a node IP as sender: the sender targeted `10.174.12.177`, or the Service lost `externalTrafficPolicy: Local`.

## References

- [Graylog Docker installation (Data Node)](https://go2docs.graylog.org/current/downloading_and_installing_graylog/docker_installation.htm)
- [Graylog Data Node configuration overrides](https://go2docs.graylog.org/current/setting_up_graylog/data_node_configuration_overrides.htm)
- [Terragrunt documentation](https://terragrunt.gruntwork.io/docs/)
