# Graylog: Design

## Architecture

```
prod-graylog namespace (all pods on k8s12-001)
├── Job volume-init        one-shot, creates subdirs and owners on the SSD volume
├── mongodb-0              StatefulSet  mongo:7.0.25             SSD volume subPath mongodb
├── graylog-datanode-0     StatefulSet  graylog-datanode:7.2.3   SSD volume subPath datanode
├── graylog-0              StatefulSet  graylog:7.2.3            SSD volume subPath graylog (journal, node-id)
│     (PVC graylog-ssd-pvc: iSCSI zvol on vite, 128 GiB, shared by the three pods above)
├── syslog-archive-0       StatefulSet  balabit/syslog-ng:4.13.0 PVC graylog-archive-pvc   NFS (HDD)  200Gi  (raw logs, mongodump)
├── CronJob archive-compress   daily, gzips archive files older than ~25h
├── CronJob mongodump          daily, writes /archive/_mongodb/*.archive.gz, keeps 14 days
├── Services
│   ├── mongodb            ClusterIP 27017
│   ├── graylog-datanode   headless 8999, 9200, 9300
│   ├── graylog            ClusterIP 9000
│   ├── graylog-syslog     NodePort TCP+UDP 31514 -> 1514 (OPNsense)
│   │                               TCP+UDP 31515 -> 1515 (FortiGate)
│   │                               TCP+UDP 31516 -> 1516 (HAProxy)
│   │                               TCP+UDP 31517 -> 1517 (Squid)          externalTrafficPolicy: Local
│   └── syslog-archive     NodePort TCP+UDP 31520 -> 5514 (all sources)     externalTrafficPolicy: Local
└── Ingress graylog        Traefik websecure, host graylog.jwfh.ca, TLS secret graylog-tls

Web:     browser -> HAProxy (graylog.jwfh.ca) -> k8s.lemarchant.jacobhouse.ca:30996 (Traefik) -> graylog:9000
OPNsense (.15.253/.15.252, LAB)  --\
                                    +--> 10.174.12.176:31514  -> Graylog input         (indexed, searchable)
                                    +--> 10.174.12.176:31520  -> syslog-ng             (raw archive on NFS)
FortiGate (lan3 10.174.4.11) -> OPNsense rule -> 10.174.12.176:31515 (Graylog) and :31520 (archive)
HAProxy ratchet (LAB .12.16), arcee (DMZ .8.17) -> 10.174.12.176:31516 (Graylog) and :31520 (archive)   [UDP]
Squid zephyr (VPN zone .3.17) -> OPNsense rule -> 10.174.12.176:31517 (Graylog) and :31520 (archive)    [UDP]
Recovery: archive file -> replay.py -> Graylog input (rebuilt Graylog)
```

## Design decisions

| ID | Decision | Alternatives and why not |
| --- | --- | --- |
| D1 | **Plain `kubernetes_*` resources, not the official Helm chart.** | The chart defaults to 3 MongoDB, 3 Data Node, 2 Graylog replicas, needs the MongoDB Community Operator (not installed), and creates volumes through `volumeClaimTemplates`, which conflicts with this repo's static PV and `existingClaim` pattern. |
| D2 | **Graylog Open 7.2.3, Data Node 7.2.3, MongoDB 7.0.25.** | Graylog 7 needs MongoDB 7.0 or later. Tags verified on Docker Hub. |
| D3 | **Single replica of everything.** | HA needs 3 Data Nodes and a MongoDB replica set. There is one worker. |
| D4 | **Skip the preflight web UI** with `GRAYLOG_SELFSIGNED_STARTUP=true`. | Preflight needs manual certificate provisioning. The official chart sets the same variable. |
| D5 | **Container UIDs follow image defaults:** MongoDB `999`, Graylog `1100`, Data Node `999`, syslog-ng `10001` (`var.archive_run_as_user`). | The repo uses `568` for some apps. Using it is unverified for the Data Node and syslog-ng (K6). |
| D6 | **The archive NFS PV uses `mount_options = ["nfsvers=4.1", "hard", "noatime"]`** (variable `nfs_mount_options`). | Repo PVs set none. If the TrueNAS export allows v3 only, change `nfsvers`. |
| D7 | **NodePort for syslog and archive, not Traefik TCP/UDP entrypoints or MetalLB.** | Traefik only exposes 80/443 and changing it means editing a k3s-managed `HelmChartConfig` shared by every app. MetalLB is not installed. |
| D8 | **Separate Graylog syslog inputs per source (1514 to 1517).** | Each source needs different pipelines and its own stream and index set. |
| D9 | **`externalTrafficPolicy: Local` on all syslog services.** | `Cluster` SNATs, so the sender IP is lost. With `Local` only the node running the pod accepts traffic, so firewalls must target `10.174.12.176`, not `.177`. |
| D10 | **Graylog data (journal, node-id) lives on the SSD volume** at `/usr/share/graylog/data`. Journal max 2 GB (`GRAYLOG_MESSAGE_JOURNAL_MAX_SIZE=2gb`). | `emptyDir` loses buffered messages on restart. |
| D11 | **Modules mirror `expense-analysis`:** `namespace`, `storage`, `database`, `application`, `archive`, `ingress`. | Same Makefile and review habits. |
| D12 | **Prod only.** | Matches `ollama` and `authentik`. |
| D13 | **The SSD volume is iSCSI via Kubernetes' in-tree `iscsi` volume source** (ext4, formatted once by hand with no reserved blocks), created through `kubernetes_manifest` with CHAP (K11). `vm.max_map_count` is set by a privileged `busybox` init container on the Data Node pod (`sysctl -w vm.max_map_count=262144`). | OpenSearch on NFS risks corruption and poor performance. `local-path` is capped by the 60 GB root disk and uses `Delete` reclaim. A separate OpenSearch VM adds hosts to run. The in-tree plugin avoids installing a CSI driver, at the cost of K11. The privileged init container avoids touching the host (K10). |
| D14 | **Dual-send raw archive.** Every firewall sends to Graylog and to syslog-ng. syslog-ng does not parse (`flags(no-parse)`), so each line on disk is the exact bytes received. | A Graylog GELF output depends on Graylog being healthy. A relay in front of Graylog is another single point of failure. Two independent destinations means either side can be rebuilt from the other path (the archive is the source of truth for replay). |
| D15 | **Archive is plain files on NFS, one file per source per day, gzipped after a day.** | Append-only writes suit NFS. ZFS compression on the dataset also helps. Files are greppable without Graylog. |
| D17 | **One shared SSD volume, separated by `subPath`.** One PVC `graylog-ssd-pvc` is mounted by the Data Node (`subPath: datanode`), MongoDB (`subPath: mongodb`), and Graylog (`subPath: graylog`). A one-shot `kubernetes_job` named `volume-init` runs first as root and does `mkdir -p` and `chown` (`999:999` on `datanode` and `mongodb`, `1100:1100` on `graylog`). The three pods set `run_as_user` but no `fs_group`, so the kubelet does not recursively re-own the shared volume. | Three separate LUNs would give capacity isolation but you chose one volume. Different `fsGroup` values on one volume make each pod's start re-chown the others' data. |
| D18 | **Each source has its own index set and a fixed size ceiling.** Ceilings: `opnsense_` 32 GiB, `fortigate_` 20 GiB, `haproxy_` 24 GiB, `squid_` 24 GiB (100 GiB total). Rotation and retention are by index size and count, never by days. | One shared set or day-based retention lets the noisiest source (probably `filterlog`) push the others out, or overfill the volume on a bad day. Per-set ceilings mean a flood from one source only evicts that source's oldest data. Adjust after a week of real numbers (T10). |
| D19 | **Raise the Data Node disk watermarks with an override file.** A ConfigMap `datanode-overrides` holds `cluster.routing.allocation.disk.watermark.low = 90%`, `.high = 93%`, `.flood_stage = 96%`. It is mounted read-only into the Data Node and referenced by `GRAYLOG_DATANODE_OPENSEARCH_CONFIGURATION_OVERRIDES_FILE`. | With default watermarks (85% low), 100 GiB of indices on a 126 GiB filesystem leaves no room before new index creation is blocked (K16). Percentages of 90, 93, 96 leave about 12 GiB below the low mark. |
| D16 | **Replay goes through the normal syslog inputs.** | Graylog's syslog inputs take the timestamp from the message header (override date allowed), so OPNsense messages keep original times. FortiGate gets a pipeline rule (below). |

## Repository layout

```
apps/graylog/
├── .gitignore                         # copy from apps/authentik/.gitignore
├── Makefile                           # copy apps/authentik/Makefile, adjust names and graph
├── README.md
├── scripts/replay.py                  # replay tool (below)
├── environments/prod/
│   ├── backend.hcl                    # app_name = "graylog"
│   ├── namespace/terragrunt.hcl
│   ├── storage/terragrunt.hcl
│   ├── database/terragrunt.hcl
│   ├── application/terragrunt.hcl
│   ├── archive/terragrunt.hcl
│   └── ingress/terragrunt.hcl
└── src/modules/
    └── {namespace,storage,database,application,archive,ingress}/{main,variables,outputs,locals,configuration}.tf
```

`environments/prod/backend.hcl`:

```hcl
inputs = {
  app_name         = "graylog"
  environment      = "prod"
  aws_region       = "ca-central-1"
  terraform_bucket = "501832840076-terraform-state-cac1"
  profile_name     = "prod-apps-terraform-deployer"
}
```

Each `terragrunt.hcl` uses `include "root" { path = find_in_parent_folders() }` and `terraform { source = "../../../../..//apps/graylog/src/modules/<module>" }`, as `apps/ollama` does. Dependencies and `mock_outputs` follow `apps/ollama/environments/prod/storage/terragrunt.hcl`.

```
namespace -> storage -> database -> application
                    \-> archive
namespace -> ingress
```

## SSM configuration: `/apps/prod/graylog/configuration`

SecureString JSON. Read in every module via `modules/configuration` with `app_name = "graylog"`.

```json
{
  "app": {
    "domain_name": "graylog.jwfh.ca",
    "timezone": "America/St_Johns",
    "password_secret": "<96 random alphanumeric chars>",
    "root_password_sha2": "<sha256 hex of the admin password>",
    "mongodb_root_password": "<random>",
    "mongodb_graylog_password": "<random, no : / ? # [ ] @ characters>"
  },
  "ingress": { "class_name": "traefik" },
  "nfs": {
    "server": "<HDD TrueNAS host that holds the archive dataset, NOT vite>",
    "archive_path": "/mnt/pool0/kubernetes/graylog/archive"
  },
  "iscsi": {
    "portal": "10.174.12.125:3260",
    "iqn": "iqn.2005-10.org.freenas.ctl:graylog-data-volume",
    "lun": 0,
    "fs_type": "ext4",
    "chap_username": "<CHAP user for auth tag 1>",
    "chap_secret": "<CHAP secret for auth tag 1>"
  }
}
```

The IQN, portal, and LUN are the real values read from `vite`. `nfs.server` is the HDD TrueNAS that holds the archive dataset. Other apps' `nfs.server` is `vite` (the SSD node), so do not copy it. The CHAP user and secret come from `vite`'s iSCSI Authorized Access entry for auth tag 1. If that entry uses mutual CHAP (`peeruser` set), add `chap_peer_username` and `chap_peer_secret` and use the `_in` keys in the Secret below. Mark all of these `sensitive` in Terraform.

Generating the secrets:

```bash
LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 96; echo           # password_secret
printf %s 'your-admin-password' | sha256sum | cut -d' ' -f1             # root_password_sha2
```

`password_secret` is shared by Graylog and the Data Node and must never change after first start (it encrypts stored values and the Data Node CA). Mark Terraform locals and outputs for secrets `sensitive`.

## Module specifications

### `namespace`

- `kubernetes_namespace.graylog`, name `${var.environment}-graylog`, standard labels (copy `apps/ollama/src/modules/namespace`).
- `kubernetes_secret.credentials` named `graylog-secrets`, keys `password-secret`, `root-password-sha2`, `mongodb-root-password`, `mongodb-graylog-password`.
- Outputs: `namespace`, `secrets_name`.

### `storage`

Two PV/PVC pairs and one init job.

| PV / PVC | Source | Access | Class | Variable (default) |
| --- | --- | --- | --- | --- |
| `${ns}-ssd-pv` / `graylog-ssd-pvc` | iSCSI on `vite` | RWO | `iscsi` | `ssd_storage_size` (`128Gi`) |
| `${ns}-archive-pv` / `graylog-archive-pvc` | NFS `nfs.archive_path` | RWX | `nfs` | `archive_storage_size` (`200Gi`) |

The archive pair copies `apps/ollama/src/modules/storage/main.tf` and adds `mount_options = var.nfs_mount_options`.

iSCSI credentials Secret (type `kubernetes.io/iscsi-chap`, in the app namespace):

```hcl
resource "kubernetes_secret" "iscsi_chap" {
  metadata {
    name      = "graylog-iscsi-chap"
    namespace = var.namespace
  }
  type = "kubernetes.io/iscsi-chap"
  data = {
    "node.session.auth.username" = local.iscsi_chap_username
    "node.session.auth.password" = local.iscsi_chap_secret
  }
}
```

iSCSI PV. The `kubernetes_persistent_volume` resource cannot express CHAP (its `iscsi` block has no `chapAuthSession` or `secretRef`), so use `kubernetes_manifest`:

```hcl
resource "kubernetes_manifest" "ssd_pv" {
  manifest = {
    apiVersion = "v1"
    kind       = "PersistentVolume"
    metadata = {
      name   = "${var.namespace}-ssd-pv"
      labels = { app = "graylog", type = "ssd", namespace = var.namespace }
    }
    spec = {
      capacity                      = { storage = var.ssd_storage_size }
      accessModes                   = ["ReadWriteOnce"]
      persistentVolumeReclaimPolicy = "Retain"
      storageClassName              = "iscsi"
      iscsi = {
        targetPortal      = local.iscsi_portal
        iqn               = local.iscsi_iqn
        lun               = local.iscsi_lun
        fsType            = local.iscsi_fs_type
        chapAuthDiscovery = false
        chapAuthSession   = true
        secretRef = {
          name      = kubernetes_secret.iscsi_chap.metadata[0].name
          namespace = var.namespace
        }
      }
    }
  }
}
```

`chapAuthDiscovery` is false because the portal's discovery auth is off. The PVC (`kubernetes_persistent_volume_claim`) binds with `volume_name = kubernetes_manifest.ssd_pv.manifest.metadata.name`. `kubernetes_manifest` needs a reachable cluster at plan time, which the repo's kubeconfig-based provider already provides. Check the provider version constraint (`~> 2.23`) supports it. It does in 2.x. The Secret is also stored in Terraform state, as with other secrets in this repo.

with `persistent_volume_reclaim_policy = "Retain"`, `storage_class_name = "iscsi"` (a label only, same trick as `nfs`), and the PVC bound by `volume_name`. The PV is 128Gi, matching the 128 GiB zvol (Kubernetes does not check the real size, so keep it equal to or below the zvol). The LUN is formatted by hand with `mkfs.ext4 -m 0` (prerequisite 2), so usable space is about 126 GiB.

`kubernetes_job.volume_init` (`wait_for_completion = true`, `backoff_limit = 2`): image `busybox:1.37`, `run_as_user = 0`, mounts `graylog-ssd-pvc` at `/vol`, runs:

```
mkdir -p /vol/datanode /vol/mongodb /vol/graylog/data /vol/graylog/journal &&
chown -R 999:999 /vol/datanode /vol/mongodb &&
chown -R 1100:1100 /vol/graylog &&
chmod 750 /vol/datanode /vol/mongodb /vol/graylog
```

The job is idempotent. The control-plane node affinity applies here too, so the job runs on `k8s12-001`. It drops all capabilities except `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`. The resource is `kubernetes_job` (batch/v1). Other modules depend on `storage`, so the job finishes before any pod mounts the volume.

Outputs: `ssd_pvc_name`, `archive_pvc_name`.

### `database` (MongoDB)

- `kubernetes_stateful_set.mongodb`, 1 replica, `service_name = "mongodb"`, labels `app=mongodb, component=database`.
- Control-plane toleration and `DoesNotExist` node affinity (as `expense-analysis/.../database/main.tf`).
- Image `mongo:7.0.25`. `run_as_user=999`, `run_as_group=999`, `run_as_non_root=true`, no `fs_group` (D17), `allow_privilege_escalation=false`, drop `ALL`.
- Env: `MONGO_INITDB_ROOT_USERNAME=root`, `MONGO_INITDB_ROOT_PASSWORD` and `MONGO_GRAYLOG_PASSWORD` from `graylog-secrets`.
- ConfigMap `mongodb-init` mounted at `/docker-entrypoint-initdb.d/10-graylog-user.js`: `db.getSiblingDB("graylog").createUser({user:"graylog", pwd:process.env.MONGO_GRAYLOG_PASSWORD, roles:[{role:"dbOwner", db:"graylog"}]})`. Init scripts run only on an empty data dir, so password rotation later is manual.
- Args `--bind_ip_all`, `--wiredTigerCacheSizeGB=1`. `graylog-ssd-pvc` mounted at `/data/db` with `sub_path = "mongodb"`. `emptyDir` at `/data/configdb`.
- Resources: requests `250m`/`1Gi`, limits `2` CPU/`2Gi`.
- Probes: `exec` `mongosh --quiet --eval 'db.adminCommand("ping").ok' -u root -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin` (liveness delay 30s, readiness 10s).
- `kubernetes_service.mongodb` ClusterIP 27017.

### `application` (Data Node and Graylog)

Both pods get the control-plane toleration and affinity. Both read `password-secret` from `graylog-secrets`. The Mongo URI lives in one Secret `graylog-mongodb-uri` (key `uri`, value `mongodb://graylog:<url-encoded pw>@mongodb:27017/graylog?authSource=graylog`) created by the `database` module and used by Graylog, the Data Node, and the mongodump CronJob through `secret_key_ref`. It is never inlined in a pod spec.

**Data Node** (`kubernetes_stateful_set.datanode`, 1 replica, headless service `graylog-datanode`):

| Item | Value |
| --- | --- |
| Image | `graylog/graylog-datanode:7.2.3` (`var.datanode_image_tag`) |
| Init container | `busybox:1.37`, `privileged = true`, `run_as_user = 0`, command `sysctl -w vm.max_map_count=262144`. Gated by `var.datanode_sysctl_init` (default `true`). |
| Security (main container) | `run_as_user=999`, `run_as_group=999`, no `fs_group` (D17), drop `ALL` then add `CHOWN, DAC_OVERRIDE, FOWNER, SETUID, SETGID` (the official chart does the same), `allow_privilege_escalation=false` |
| Env | `GRAYLOG_DATANODE_NODE_NAME=$(POD_NAME).graylog-datanode.<ns>.svc.cluster.local`, `GRAYLOG_DATANODE_NODE_ID_FILE=/var/lib/graylog-datanode/node-id`, `GRAYLOG_DATANODE_PASSWORD_SECRET`, `GRAYLOG_DATANODE_MONGODB_URI`, `GRAYLOG_DATANODE_OPENSEARCH_HEAP=3g` (about 25 shards and 100 GiB of indices), `GRAYLOG_DATANODE_OPENSEARCH_CONFIGURATION_OVERRIDES_FILE=/etc/graylog/datanode/overrides.conf` (D19), `JAVA_OPTS=-Xms1g -Xmx1g` |
| Volume | `graylog-ssd-pvc`, `sub_path = "datanode"`, at `/var/lib/graylog-datanode` |
| Ports | 8999 (API), 9200, 9300 |
| Resources | requests `500m`/`4Gi`, limits `2` CPU/`7Gi` |
| Overrides | ConfigMap `datanode-overrides` (key `overrides.conf`) mounted at `/etc/graylog/datanode/overrides.conf` with `sub_path = "overrides.conf"`, read-only. Contents: `cluster.routing.allocation.disk.watermark.low = 90%`, `cluster.routing.allocation.disk.watermark.high = 93%`, `cluster.routing.allocation.disk.watermark.flood_stage = 96%` (one property per line). Confirm the env var name against the Data Node configuration reference (`opensearch_configuration_overrides_file`). |
| Probes | startup TCP 8999 (`failureThreshold=30`, `periodSeconds=10`), readiness TCP 8999 |

**Graylog** (`kubernetes_stateful_set.graylog`, 1 replica, service `graylog`):

| Item | Value |
| --- | --- |
| Image | `graylog/graylog:7.2.3` (`var.graylog_image_tag`) |
| Command | `/usr/bin/tini -- /docker-entrypoint.sh` (as in the Graylog compose file) |
| Security | `run_as_user=1100`, `run_as_group=1100`, no `fs_group` (D17), `run_as_non_root=true`, drop `ALL` |
| Env | `GRAYLOG_NODE_ID_FILE=/usr/share/graylog/data/data/node-id`, `GRAYLOG_PASSWORD_SECRET`, `GRAYLOG_ROOT_PASSWORD_SHA2`, `GRAYLOG_ROOT_TIMEZONE`, `GRAYLOG_HTTP_BIND_ADDRESS=0.0.0.0:9000`, `GRAYLOG_HTTP_EXTERNAL_URI=https://<domain>/`, `GRAYLOG_HTTP_PUBLISH_URI=http://$(POD_NAME).graylog.<ns>.svc.cluster.local:9000/`, `GRAYLOG_MONGODB_URI` from secret, `GRAYLOG_SELFSIGNED_STARTUP=true`, `GRAYLOG_SERVER_JAVA_OPTS=-Xms1g -Xmx1g`, `GRAYLOG_MESSAGE_JOURNAL_MAX_SIZE=2gb`, `GRAYLOG_UDP_RECVBUFFER_SIZES=1048576`, `GRAYLOG_TRUSTED_PROXIES=172.20.0.0/18` (cluster CIDR) |
| Volume | `graylog-ssd-pvc`, `sub_path = "graylog"`, at `/usr/share/graylog/data` |
| Ports | 9000, and 1514 to 1517 (tcp and udp) |
| Resources | requests `1`/`2Gi`, limits `4` CPU/`3Gi` |
| Probes | startup, liveness, readiness `http_get /api/system/lbstatus` on 9000 (startup `failureThreshold=30`, `periodSeconds=10`) |
| Termination | `termination_grace_period_seconds = 120` |
| Init ordering | busybox `init_container` waits for TCP `mongodb:27017` and `graylog-datanode:8999`. |

Services:

```hcl
resource "kubernetes_service" "graylog_syslog" {
  metadata { name = "graylog-syslog"  namespace = var.namespace }
  spec {
    type                    = "NodePort"
    external_traffic_policy = "Local"
    selector                = { app = "graylog" }
    port { name = "opnsense-tcp"  protocol = "TCP" port = 1514 target_port = 1514 node_port = 31514 }
    port { name = "opnsense-udp"  protocol = "UDP" port = 1514 target_port = 1514 node_port = 31514 }
    port { name = "fortigate-tcp" protocol = "TCP" port = 1515 target_port = 1515 node_port = 31515 }
    port { name = "fortigate-udp" protocol = "UDP" port = 1515 target_port = 1515 node_port = 31515 }
    port { name = "haproxy-tcp"   protocol = "TCP" port = 1516 target_port = 1516 node_port = 31516 }
    port { name = "haproxy-udp"   protocol = "UDP" port = 1516 target_port = 1516 node_port = 31516 }
    port { name = "squid-tcp"     protocol = "TCP" port = 1517 target_port = 1517 node_port = 31517 }
    port { name = "squid-udp"     protocol = "UDP" port = 1517 target_port = 1517 node_port = 31517 }
  }
}
```

Mixed TCP and UDP ports in one Service are valid in Kubernetes 1.33. `graylog` (ClusterIP 9000) is a separate Service. `graylog-datanode` is headless (`cluster_ip = "None"`, `publish_not_ready_addresses = true`).

### `archive` (syslog-ng collector and jobs)

**StatefulSet `syslog-archive`** (1 replica), image `balabit/syslog-ng:4.13.0` (tag verified on Docker Hub), control-plane toleration and affinity, `run_as_user = var.archive_run_as_user` (default `10001`), `run_as_non_root`, drop `ALL`, `fs_group` to match. Mounts: PVC at `/archive`, ConfigMap at `/config`, `emptyDir` at `/tmp`. Args:

```
["-F", "--no-caps", "-f", "/config/syslog-ng.conf",
 "--persist-file=/tmp/syslog-ng.persist", "--pidfile=/tmp/syslog-ng.pid", "--control=/tmp/syslog-ng.ctl"]
```

Ports 5514 TCP and UDP. Resources: requests `100m`/`128Mi`, limits `1` CPU/`512Mi`. Probes: TCP 5514 (readiness and liveness). Verify the image runs as a non-root user with these flags (K6); if it does not, run as root with only the archive volume writable.

ConfigMap `syslog-ng.conf`:

```
@version: 4.13
options {
  create-dirs(yes); dir-perm(0755); perm(0644);
  use-fqdn(no); keep-hostname(yes); stats(freq(0));
};
source s_net {
  network(transport("udp") port(5514) so-rcvbuf(4194304) flags(no-parse));
  network(transport("tcp") port(5514) max-connections(200) flags(no-parse));
};
destination d_archive {
  file("/archive/${SOURCEIP}/${R_YEAR}-${R_MONTH}-${R_DAY}.log"
       template("${MSG}\n") create-dirs(yes));
};
log { source(s_net); destination(d_archive); };
```

`no-parse` keeps the full received text (including the `<PRI>` prefix) in `${MSG}`, so the file holds the original line. File names use the receive time and the sender's IP. Confirm the exact macro names with `syslog-ng --version` and the config check `syslog-ng -s -f /config/syslog-ng.conf`, because macro behavior under `no-parse` is the part I have not run.

**Service `syslog-archive`**: NodePort `31520` (TCP and UDP) to 5514, `externalTrafficPolicy: Local`.

**CronJob `archive-compress`** (daily 03:00): `busybox:1.37`, mounts the archive PVC, runs `find /archive -type f -name '*.log' -mmin +1500 -exec gzip {} +`. `concurrency_policy = "Forbid"`. Runs as `archive_run_as_user`.

**CronJob `mongodump`** (daily 03:30): image `mongo:7.0.25`, `run_as_user=999`, mounts the archive PVC, runs

```
mkdir -p /archive/_mongodb &&
mongodump --uri "$MONGO_URI" --archive=/archive/_mongodb/graylog-$(date +%F).archive.gz --gzip &&
find /archive/_mongodb -name '*.archive.gz' -mtime +14 -delete
```

with `MONGO_URI` from `graylog-mongodb-uri` (key `uri`). The job runs as the archive user, not UID 999, so it can write to the NFS dataset.

There is no deletion of raw archive logs. Size is bounded by the dataset quota. Prune manually or add a retention CronJob later.

### `ingress`

Copy `apps/jellyfin/src/modules/ingress` with: name `graylog`, backend service `graylog` port `9000`, host `local.domain_name`, annotations `traefik.ingress.kubernetes.io/router.entrypoints = websecure` and `router.tls = "true"`, self-signed `tls_private_key`, `tls_self_signed_cert`, and `kubernetes_secret` `graylog-tls`.

## Environment `terragrunt.hcl` inputs (prod)

| Module | Inputs |
| --- | --- |
| namespace | `environment = "prod"` |
| storage | `environment`, `namespace`, `ssd_storage_size = "128Gi"`, `archive_storage_size = "200Gi"` |
| database | `environment`, `namespace`, `secrets_name`, `pvc_name = dependency.storage.outputs.ssd_pvc_name` |
| application | `environment`, `namespace`, `secrets_name`, `ssd_pvc_name`, `graylog_image_tag = "7.2.3"`, `datanode_image_tag = "7.2.3"`, `datanode_sysctl_init = true` |
| archive | `environment`, `namespace`, `secrets_name`, `archive_pvc_name`, `archive_run_as_user = 10001` |
| ingress | `environment`, `namespace` |

## HAProxy change (`ansible/internal-haproxy.yml`)

Add next to `jenkins`, then run the existing playbook (`ansible-playbook -i inventory/hosts.yml internal-haproxy.yml`). The file has uncommitted changes today, so review `git diff` first.

```yaml
      graylog:
        mode: http
        balance: sticky
        port: 30996
        ssl: true
        check_sni: true
        domain_name: graylog.jwfh.ca
        servers:
          - k8s.lemarchant.jacobhouse.ca
```

## Syslog source configuration

### Graylog inputs (created in the UI, see T10)

| Input | Type | Bind | Port | Notes |
| --- | --- | --- | --- | --- |
| `opnsense-syslog-udp` | Syslog UDP | `0.0.0.0` | `1514` | Allow overriding date: on |
| `opnsense-syslog-tcp` | Syslog TCP | `0.0.0.0` | `1514` | Newline delimiter (default) |
| `fortigate-syslog-udp` | Syslog UDP | `0.0.0.0` | `1515` | |
| `fortigate-syslog-tcp` | Syslog TCP | `0.0.0.0` | `1515` | |
| `haproxy-syslog-udp` | Syslog UDP | `0.0.0.0` | `1516` | |
| `haproxy-syslog-tcp` | Syslog TCP | `0.0.0.0` | `1516` | Not used by FreeBSD `syslogd`, kept for later |
| `squid-syslog-udp` | Syslog UDP | `0.0.0.0` | `1517` | |
| `squid-syslog-tcp` | Syslog TCP | `0.0.0.0` | `1517` | Not used by FreeBSD `syslogd`, kept for later |

Streams: `OPNsense`, `FortiGate`, `HAProxy`, `Squid`. Each stream has one rule (`gl2_source_input` is one of that source's inputs), its own index set, and "Remove matches from Default Stream" on.

Index set budget (D18). Each set uses 1 shard and 0 replicas, rotation strategy `Index Size`, retention strategy `Delete`:

| Index set | Rotate at | Max indices | Ceiling | Why this share |
| --- | --- | --- | --- | --- |
| `opnsense_` | 4 GiB | 8 | 32 GiB | Likely the largest source because of `filterlog` |
| `fortigate_` | 4 GiB | 5 | 20 GiB | Edge firewall, traffic logs |
| `haproxy_` | 4 GiB | 6 | 24 GiB | Access logs from two proxies |
| `squid_` | 4 GiB | 6 | 24 GiB | Proxy access logs |
| | | | **100 GiB** | About 25 shards in total, which a 3 GiB heap handles. Larger indices mean fewer shards. |

Space accounting on the ~126 GiB filesystem: 100 GiB indices plus about 5 GiB for MongoDB and the journal is about 105 GiB, or 83% used. Add a few GiB of temporary space while a 4 GiB shard merges and a bit past each rotation. The raised watermarks (D19) put the low mark at about 113 GiB, so there is roughly 8 GiB between normal peak use and the first limit. If the watermark override does not take effect, cut ceilings to 90 GiB (see K16).

Firewalls get 52% of the budget. HAProxy and Squid together get 48%. If a set is quiet, its window is long. If it is noisy, only its own oldest data is deleted. Deletion happens in 4 GiB steps. After a week, read **System > Indices** and move space between sets (keep the total at 100 GiB). Older data comes from the archive via replay.

Optional later: setting `index.codec = best_compression` (an allowlisted override) trades CPU for smaller indices. Not enabled here.

### OPNsense (both `fw-opn-1` and `fw-opn-2`)

**System > Settings > Logging > Targets > Add**, twice:

| Field | Target 1 (Graylog) | Target 2 (archive) |
| --- | --- | --- |
| Transport | `TCP(4)` (`UDP(4)` for first smoke test) | `TCP(4)` |
| Applications | empty (all) | empty (all) |
| Levels | `info` and above | `info` and above |
| Hostname | `10.174.12.176` | `10.174.12.176` |
| Port | `31514` | `31520` |
| RFC5424 | enabled | enabled |
| Description | `graylog` | `graylog-archive` |

Apply. Repeat on `fw-opn-2` unless your `hasync` setting syncs syslog targets (check **System > High Availability > Settings**). Do not assume it does.

Firewall: nothing to add. Logs are generated by the firewall toward its directly connected LAB subnet, and interface rules do not apply to locally originated traffic. If a test message is missing, check **Firewall > Log Files > Live View**.

`filterlog` only contains packets matched by rules with **Log** enabled (and the default block rule if "Log packets matched from the default block rules" is on under **Firewall > Settings > Advanced**). Enable **Log** on the rules you want to see.

Pipeline rule on the `OPNsense` stream (validate indexes against a real message in the Pipeline simulator first):

```
rule "opnsense filterlog base fields"
when has_field("application_name") && to_string($message.application_name) == "filterlog"
then
  let f = split(",", to_string($message.message));
  set_field("fw_rule_number", f[0]);
  set_field("fw_interface",   f[4]);
  set_field("fw_reason",      f[5]);
  set_field("fw_action",      f[6]);
  set_field("fw_direction",   f[7]);
  set_field("fw_ip_version",  f[8]);
end
```

### FortiGate

CLI on each unit. Source IP is pinned to the MGMT interface so traffic enters OPNsense on `lan` and not through the transit network.

```
config log syslogd setting
    set status enable
    set server "10.174.12.176"
    set mode udp                  # first test. then try legacy-reliable (K5)
    set port 31515
    set facility local7
    set source-ip "10.174.4.11"
    set format default
end
config log syslogd2 setting
    set status enable
    set server "10.174.12.176"
    set mode udp
    set port 31520
    set facility local7
    set source-ip "10.174.4.11"
    set format default
end
config log syslogd filter
    set severity information
    set forward-traffic enable
    set local-traffic enable
    set multicast-traffic enable
    set sniffer-traffic disable
    set anomaly enable
    set voip disable
end
```

Repeat `config log syslogd2 filter` the same way. Confirm the policies you care about log traffic (`set logtraffic all` or `utm`), and set `set fwpolicy-implicit-log enable` under `config log setting` for implicit-deny logging. Key names differ across FortiOS versions. Run `show full-configuration` inside `config log syslogd setting` to see yours. To test, generate an event (an admin login) and watch the Graylog input and the archive file.

Pipeline rule on the `FortiGate` stream (FortiGate puts the real event time in `date` and `time` fields, not in a syslog header):

```
rule "fortigate key=value and timestamp"
when has_field("message")
then
  let kv = key_value(value: to_string($message.message), delimiters: " ", kv_delimiters: "=", trim_value_chars: "\"");
  set_fields(kv);
  let ts = parse_date(
    value: concat(to_string(kv.date), concat(" ", to_string(kv.time))),
    pattern: "yyyy-MM-dd HH:mm:ss",
    timezone: "America/St_Johns");
  set_field("timestamp", ts);
end
```

Quoted values that contain spaces can break space-delimited `key_value`. Test with real messages in the Pipeline simulator, and fall back to a `grok` pattern if needed. Keep the timezone in sync with the FortiGate's configured timezone (`set timezone 17` in the config; confirm it maps to the same zone).

### OPNsense rule for the FortiGate (MGMT to LAB)

On `fw-opn-1` (and `fw-opn-2` if rules do not sync). Alias `Graylog_Syslog_Ports` (Port: `31515,31520`), host alias `Graylog_Node` (`10.174.12.176`). Rule on the `lan` (MGMT) interface:

| Field | Value |
| --- | --- |
| Action | Pass |
| Interface | `lan` |
| Protocol | TCP/UDP |
| Source | `10.174.4.11/32` (add any second FortiGate IP) |
| Destination | `Graylog_Node` |
| Destination port | `Graylog_Syslog_Ports` |
| Log | on (temporarily) |
| Description | `FortiGate syslog to Graylog and archive` |

Place it before existing rule 300 (order matters in OPNsense). Update `network/docs/04-zone-firewall-profiles.md` if you track rules there. The `os-git-backup` plugin will commit the OPNsense config change.

### HAProxy (`ratchet` and `arcee`, both FreeBSD)

Today the `haproxy` role logs through `/dev/log` (`local0`, `local1`) into FreeBSD `syslogd`, which writes `/var/log/haproxy.log`. Keep that and add forwarding.

Role change in `ansible/roles/haproxy/templates/haproxy/syslog.conf.j2`: add before the `include` lines:

```
local0.*;local1.*					@{{ graylog_syslog_host }}:{{ graylog_haproxy_port }}
local0.*;local1.*					@{{ graylog_syslog_host }}:{{ graylog_archive_port }}
```

Defaults in `ansible/roles/haproxy/vars/main.yml`: `graylog_syslog_host: 10.174.12.176`, `graylog_haproxy_port: 31516`, `graylog_archive_port: 31520`, and a switch `haproxy_forward_logs: true` that wraps the two lines in `{% if %}`. The existing `restart syslogd` handler applies the change. Run the `internal-haproxy.yml` and `external-haproxy.yml` playbooks.

Notes:
- FreeBSD `syslogd` forwards RFC 3164 over UDP only (K14). Messages carry the sending host's name, so the stream and `source` field separate `ratchet` from `arcee`.
- Confirm `option httplog` is in `haproxy.cfg.j2` defaults. Without it the lines are not the standard HTTP format and the parsing rule below fails. Adding it changes log content only.
- Syslog from `ratchet` stays inside LAB (no firewall rule). `arcee` needs the DMZ rule below.

Pipeline rule on the `HAProxy` stream (uses Graylog's built-in `HAPROXYHTTP` grok pattern, confirm it exists under **System > Grok Patterns**, else import it):

```
rule "haproxy http log"
when has_field("message")
then
  let m = grok(pattern: "%{HAPROXYHTTP}", value: to_string($message.message), only_named_captures: true);
  set_fields(m);
end
```

Validate in the Pipeline simulator with a real line. The field names (`client_ip`, `backend_name`, `http_status_code`, `time_request`, and so on) come from that pattern.

### Squid (`zephyr`, FreeBSD)

Role change in `ansible/roles/squid/tasks/main.yml`: add to the `squid.conf` content:

```
access_log stdio:<existing-path>/access.log squid
access_log syslog:local2.info squid
```

Find the current default path on `zephyr` first (`squid -k parse` or `grep -r access.log /usr/local/etc/squid`). Declaring any `access_log` replaces the built-in default, so the first line must keep the file log you have today.

Add a second task that writes `/etc/syslog.d/graylog.conf` on `zephyr`:

```
local2.*					@10.174.12.176:31517
local2.*					@10.174.12.176:31520
```

and a `restart syslogd` handler (the `squid` role has only `Restart squid`). FreeBSD's default `/etc/syslog.conf` includes `/etc/syslog.d`. Confirm that on the host. Run `squid.yml`.

Pipeline rule on the `Squid` stream (native Squid log format):

```
rule "squid access log"
when has_field("message")
then
  let m = grok(
    pattern: "%{NUMBER:squid_epoch}\\s+%{NUMBER:squid_elapsed_ms}\\s+%{IPORHOST:client_ip}\\s+%{WORD:squid_result}/%{NUMBER:http_status}\\s+%{NUMBER:bytes}\\s+%{WORD:http_method}\\s+%{NOTSPACE:url}\\s+%{NOTSPACE:squid_user}\\s+%{WORD:squid_hier}/%{NOTSPACE:upstream}\\s+%{NOTSPACE:content_type}",
    value: to_string($message.message),
    only_named_captures: true);
  set_fields(m);
end
```

Check the escaping and the line format in the simulator. A syslog `access_log` line may arrive without the leading epoch time depending on the format, in which case drop the first token from the pattern.

### OPNsense rules for HAProxy and Squid (DMZ and VPN to LAB)

On `fw-opn-1` (and `fw-opn-2` if rules do not sync). Aliases: `Graylog_HAProxy_Ports` (Port: `31516,31520`), `Graylog_Squid_Ports` (Port: `31517,31520`), reuse `Graylog_Node`. Rules, UDP:

| Interface | Source | Destination | Port alias | Description |
| --- | --- | --- | --- | --- |
| `opt4` (DMZ) | `10.174.8.17/32` (`arcee`) | `Graylog_Node` | `Graylog_HAProxy_Ports` | `HAProxy syslog to Graylog and archive` |
| `opt5` (VPN) | `10.174.3.17/32` (`zephyr`) | `Graylog_Node` | `Graylog_Squid_Ports` | `Squid syslog to Graylog and archive` |

Rules for the VPN zone must not set the NordVPN gateway or the session tag that existing VPN rules use (K13). Place both above any existing block or tag rules on those interfaces. `ratchet` is in LAB, same subnet as the nodes, so it needs no rule. Update `network/docs/04-zone-firewall-profiles.md` if you track rules there.

## Replay

`apps/graylog/scripts/replay.py` reads raw log lines from stdin and sends them to a Graylog syslog input, throttled. It needs only the Python standard library.

```python
#!/usr/bin/env python3
"""Replay archived syslog lines into a Graylog syslog input.

usage: replay.py HOST PORT [--proto tcp|udp] [--rate LINES_PER_SEC]
Lines come from stdin (one syslog message per line).
"""
import argparse, socket, sys, time

p = argparse.ArgumentParser()
p.add_argument("host")
p.add_argument("port", type=int)
p.add_argument("--proto", choices=["tcp", "udp"], default="tcp")
p.add_argument("--rate", type=int, default=500)
a = p.parse_args()

if a.proto == "tcp":
    s = socket.create_connection((a.host, a.port))
    send = lambda b: s.sendall(b + b"\n")
else:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    send = lambda b: s.sendto(b, (a.host, a.port))

n, t0 = 0, time.monotonic()
for line in sys.stdin.buffer:
    line = line.rstrip(b"\r\n")
    if not line:
        continue
    send(line)
    n += 1
    if n % a.rate == 0:
        delay = n / a.rate - (time.monotonic() - t0)
        if delay > 0:
            time.sleep(delay)
print(f"sent {n} lines", file=sys.stderr)
```

Example (replay one OPNsense unit's logs for 3 days into the OPNsense input over TCP; run from a workstation with `kubectl` access):

```bash
for d in 2026-12-01 2026-12-02 2026-12-03; do
  kubectl -n prod-graylog exec syslog-archive-0 -- sh -c \
    "zcat -f /archive/10.174.15.253/$d.log* 2>/dev/null"
done | ./replay.py 10.174.12.176 31514 --proto tcp --rate 500
```

Rules:
- Replay only into a rebuilt (empty or gap-filled) Graylog. Replaying on top of existing data creates duplicates.
- Map each source directory to its input: OPNsense IPs to `31514`, the FortiGate (`10.174.4.11`) to `31515`, `ratchet` (`10.174.12.16`) and `arcee` (`10.174.8.17`) to `31516`, `zephyr` (`10.174.3.17`) to `31517`.
- `gl2_remote_ip` on replayed messages is the replay host. The firewall hostname inside the message (`source`, `devname`) is still correct.
- If the syslog-ng container lacks `zcat`, run `gzip -dc` from a workstation with the dataset mounted read-only instead.

## Day-2 notes

- **Upgrades:** change `graylog_image_tag` and `datanode_image_tag` together and stay on the same minor version. Check the latest nightly `mongodump` in `/archive/_mongodb/` first, and take a ZFS snapshot of the zvol. Do not skip minor versions.
- **Backups:**
  - SSD zvol on `vite`: periodic ZFS snapshots. They are crash-consistent, which OpenSearch and MongoDB tolerate. Keep a short history (for example 7 daily), since the SSD is small.
  - Archive dataset: periodic snapshots, and optionally ZFS replication to `ritchie`. This dataset is the replay source of truth and also holds the nightly `mongodump`.
  - `password_secret` in SSM is required to read restored data.
- **Rebuild recipe:** restore the `mongodump` into MongoDB (inputs, streams, pipelines return), let Graylog create fresh indices, then replay the archive for the period you need. Or reattach the iSCSI zvol (it holds MongoDB too) and skip replay.
- **Destroy:** all PVs are `Retain`, so `make destroy` leaves data on TrueNAS. Re-applying with the same SSM values reattaches it.
