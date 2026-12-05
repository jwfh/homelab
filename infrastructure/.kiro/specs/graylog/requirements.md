# Graylog: Requirements

Deploy Graylog Open in the k3s cluster to collect syslog from the OPNsense HA pair, the FortiGate, both HAProxy servers, and Squid. Keep a replayable raw copy of every log. Follow the existing `apps/<name>` Terragrunt/OpenTofu layout. Ansible changes are limited to log forwarding in the `haproxy` and `squid` roles.

## Verified facts about this environment

These were checked against the repo and the live cluster (read-only `kubectl`).

| Fact | Value | Source |
| --- | --- | --- |
| Nodes | `k8s12-001` (worker, `10.174.12.176`, 32 CPU / ~31 GiB, ~60 GB root disk), `k8s12-002` (control plane, `10.174.12.177`) | `kubectl get nodes`, node describe |
| Other apps avoid the control plane | Node affinity `node-role.kubernetes.io/control-plane DoesNotExist`. Graylog follows this, so everything runs on `k8s12-001`. | `apps/jellyfin`, `apps/expense-analysis` |
| Ingress | k3s Traefik, `LoadBalancer` service with `EXTERNAL-IP <pending>`. HTTPS is NodePort `30996`. Only 80/443 are exposed. | `kubectl get svc -n kube-system traefik` |
| No MetalLB, no `servicelb` | `LoadBalancer` services stay pending. | host vars, `kubectl get crd` |
| No MongoDB operator or cert-manager CRDs | The official Graylog Helm chart expects a MongoDB Community Operator, so it is not used (D1). | `kubectl get crd` |
| NFS pattern | Static `kubernetes_persistent_volume` with `storage_class_name = "nfs"`, `Retain`, bound by `volume_name` to a PVC. No `nfs` StorageClass object exists and none is needed. | `apps/ollama/src/modules/storage` |
| Default StorageClass | `local-path`, reclaim policy `Delete`. Not used by Graylog. | `kubectl get sc` |
| Config store | AWS SSM parameter `/apps/<env>/<app>/configuration` (JSON, SecureString) read by `modules/configuration`. | `modules/configuration` |
| External HTTPS path | HAProxy (`ansible/internal-haproxy.yml`) forwards `<name>.jwfh.ca` to `k8s.lemarchant.jacobhouse.ca:30996`. | `internal-haproxy.yml` |
| iSCSI on `vite` (read from `midclt` output) | Portal `10.174.12.125:3260` (also listening on `0.0.0.0:3260`, interface `br1` `10.174.12.125/22` in LAB). Target `graylog-data-volume`, IQN `iqn.2005-10.org.freenas.ctl:graylog-data-volume`. LUN 0 maps to extent `graylog` (type DISK, `zvol/st3/volumes/graylog`, 512-byte logical blocks). Zvol `st3/volumes/graylog`: 128 GiB, `volblocksize` 16K, sparse (`refreservation` none), 56K used. Target group uses CHAP (auth tag 1), discovery auth is off, and initiator group 1 has an empty list, which allows any initiator. | `midclt call iscsi.*`, `zfs list` on `vite` |
| Zones | k8s nodes are in LAB `10.174.12.0/22`. FortiGate `lan3` is `10.174.4.11/23` (MGMT) with a static route to `10.174.12.0/22` via `10.174.5.254`. | `network/docs`, FortiGate config |
| OPNsense pair | `fw-opn-1` and `fw-opn-2`. LAB addresses `.15.253` and `.15.252`. Config sync over `hasync`. | `network/docs/01`, OPNsense XML |
| OPNsense rule for MGMT to LAB | Rule 300 allows only TCP `22,3389`. A new rule is needed for FortiGate syslog. | `network/docs/04` |
| Current remote logging | None on either OPNsense or the FortiGate. | config files |
| HAProxy hosts | `ratchet` `10.174.12.16` (internal, LAB) and `arcee` `10.174.8.17` (external, DMZ). FreeBSD. `haproxy.cfg.j2` logs to `/dev/log` (`local0`, `local1`) and the role's `syslog.conf.j2` writes `/var/log/haproxy.log`. No remote forwarding today. | `ansible/roles/haproxy`, `inventory/hosts.yml` |
| Squid host | `zephyr` `10.174.3.17` (VPN zone `10.174.3.0/24`). FreeBSD. The `squid` role writes `squid.conf` with no logging settings, so Squid logs to its default file only. | `ansible/roles/squid`, `inventory/hosts.yml` |
| TrueNAS hosts | `vite` `10.174.12.125` (SSD, R330) hosts the iSCSI zvol. `tiny` `10.174.12.126` (primary, R530) and `ritchie` `10.174.12.128` (backup, R730xd) are the other TrueNAS hosts. Other apps' NFS volumes are on `vite` (the `nfs.server` in `/apps/prod/ollama/configuration` is `vite.lemarchant.jacobhouse.ca`), which is the SSD node, so the archive must not reuse that value. The archive host is set in this app's own `nfs.server` and must be the HDD node. | `network/docs/appendices/host-inventory.md` |

## Goals

1. Graylog web UI at `https://graylog.jwfh.ca` (variable) behind the existing HAProxy and Traefik path.
2. One 128 GiB iSCSI zvol on `vite` (SSD) holds everything that needs fast or small storage: the Data Node indices, MongoDB, and the Graylog journal. No dependency on the node's 60 GB root disk.
3. The raw log archive is the only NFS volume, on the large HDD pool, using the repo's static PV/PVC pattern.
4. OPNsense (both units), the FortiGate, both HAProxy servers, and Squid forward syslog to Graylog.
   - Each source gets its own index set with its own size budget, so no single source can use all the SSD space (D18).
5. Every message is also written to a raw archive that can be replayed into Graylog after a rebuild.
6. Secrets and TrueNAS connection details live in SSM, never in git.
7. Deploy with `make ENVIRONMENT=prod all-apply`, like other apps.

## Non-goals

- High availability (single replica of each component).
- Graylog Enterprise features (Archive, Illuminate) and any input other than syslog.
- TLS-encrypted syslog.
- A `dev` environment.
- Ansible changes beyond the `graylog` backend entry in `internal-haproxy.yml` (T8), a syslog forwarding line in the `haproxy` role, and syslog forwarding plus an `access_log` line in the `squid` role (T12.1 to T12.3). Other host-level setup is limited to what is listed under Prerequisites.
- Automating TrueNAS, OPNsense, or FortiGate. Those are documented manual steps.

## Functional requirements

| ID | Requirement |
| --- | --- |
| R1 | Namespace `prod-graylog`, labeled like other apps. |
| R2 | One NFS-backed volume for the raw archive and mongodump files. `Retain`. |
| R3 | MongoDB 7.0 single node with auth enabled. |
| R4 | One iSCSI PV (Kubernetes `iscsi` volume source, ext4, `Retain`) on `vite`, mounted by the Data Node, MongoDB, and Graylog pods through separate `subPath` directories (`datanode`, `mongodb`, `graylog`). A one-shot job creates the directories with the correct owners before the pods start. |
| R5 | Graylog server single node, with `GRAYLOG_PASSWORD_SECRET` identical on server and Data Node. |
| R6 | Web UI through a Traefik `Ingress` (`websecure`, TLS secret). HAProxy gets a `graylog` backend. |
| R7 | Syslog input "OPNsense": TCP and UDP container port `1514`, node port `31514`. |
| R8 | Syslog input "FortiGate": TCP and UDP container port `1515`, node port `31515`. |
| R9 | Syslog services use `externalTrafficPolicy: Local` so the firewall's source IP is preserved. |
| R10 | A raw log collector (syslog-ng) receives the same traffic from the firewalls on node port `31520` (TCP and UDP). It writes each message unmodified to `<archive>/<source-ip>/<YYYY-MM-DD>.log`. A daily job gzips files older than one day. |
| R11 | A replay script in the repo sends archived files for a chosen source and date range back into the matching Graylog syslog input at a throttled rate. |
| R12 | Admin password and password pepper come from SSM. Root password is supplied as a SHA-256 hash. |
| R13 | Pods run non-root and drop all capabilities, except the single sysctl init container described in D13. |
| R14 | Each workload has CPU and memory requests and limits, and probes. |
| R15 | Syslog input "HAProxy": TCP and UDP container port `1516`, node port `31516`. Receives from `ratchet` and `arcee`. |
| R16 | Syslog input "Squid": TCP and UDP container port `1517`, node port `31517`. Receives from `zephyr`. |
| R17 | Four index sets (`opnsense_`, `fortigate_`, `haproxy_`, `squid_`), each rotating and deleting by size, with ceilings that add up to 100 GiB of the roughly 126 GiB usable. HAProxy and Squid together get at least as much as the FortiGate. The Data Node watermarks are raised (K16) so that 100 GiB of indices does not trip OpenSearch's default 85% low watermark. |

## Acceptance criteria

1. `make ENVIRONMENT=prod all-apply` completes with no manual `kubectl` steps. Manual steps are the documented prerequisites, UI input creation (T10), and firewall configuration.
2. `kubectl -n prod-graylog get pods` shows `mongodb-0`, `graylog-datanode-0`, `graylog-0`, and the `syslog-archive` pod as `Ready`.
3. `https://graylog.jwfh.ca` serves the login page and the `admin` login works.
4. Deleting the four pods and letting them restart keeps all data: inputs, streams, dashboards, indexed messages, and archive files.
5. `logger -n 10.174.12.176 -P 31514 -T "graylog test"` from a LAB host shows the message in Graylog Search within 10 seconds, and `logger -n 10.174.12.176 -P 31520 -T ...` appends a line to the archive file for that source IP. Repeat with `-d` for UDP and port `31515` for the FortiGate input.
6. Messages from both `fw-opn-1` and `fw-opn-2` appear with `source` equal to the firewall hostname and `gl2_remote_ip` equal to the firewall's LAB address.
7. Messages with `devname=FW-FGT30E-1` appear, with `gl2_remote_ip` `10.174.4.11` and a timestamp matching the FortiGate's own `date`/`time` fields.
8. Replay test: delete an index set (or use a test stream), replay one archived day, and confirm message counts and timestamps match the original.
9. HAProxy messages from both `ratchet` and `arcee` appear in the `HAProxy` stream with fields parsed (client IP, backend, status code, timings). Squid messages from `zephyr` appear in the `Squid` stream with client IP, method, URL, and status parsed. Both also have archive files under their source IPs.
10. The four index set ceilings in `design.md` add up to exactly 100 GiB. `df -h` on the SSD volume stays under about 108 GiB used (roughly 85%) in steady state. After a week, no set has hit its ceiling in a way that evicts data you wanted (see T10 review).
9. `tofu plan` is clean after apply.

## Prerequisites (outside this repo's Terraform)

1. **TrueNAS iSCSI on `vite`:** already created (see the facts table). Remaining manual items: (a) read the CHAP username and secret for auth tag 1 on `vite` (`midclt call iscsi.auth.query | jq '.[] | {id, tag, user, peeruser}'` shows the user and whether mutual CHAP is set; read the secret itself in the TrueNAS UI under Sharing > iSCSI > Authorized Access) and put them in SSM (design); (b) add a periodic ZFS snapshot task on the zvol (7 daily); (c) optionally restrict the initiator group to `10.174.12.176` (K18); (d) check the free space in pool `st3` (K17).
2. **Format the LUN yourself, once, with no reserved blocks.** The kubelet would format a blank LUN with 5% reserved space, which costs about 6 GiB. After items 1 and 3, on `k8s12-001` (the iSCSI target requires CHAP, so set the credentials on the node record first):
```
IQN=iqn.2005-10.org.freenas.ctl:graylog-data-volume
P=10.174.12.125:3260
sudo iscsiadm -m discovery -t sendtargets -p $P
sudo iscsiadm -m node -T $IQN -p $P -o update -n node.session.auth.authmethod -v CHAP
sudo iscsiadm -m node -T $IQN -p $P -o update -n node.session.auth.username -v '<chap-user>'
sudo iscsiadm -m node -T $IQN -p $P -o update -n node.session.auth.password -v '<chap-secret>'
sudo iscsiadm -m node -T $IQN -p $P --login
ls -l /dev/disk/by-path/ | grep $IQN
sudo mkfs.ext4 -m 0 -L graylog <device-for-lun-0>
sudo iscsiadm -m node -T $IQN -p $P --logout
sudo iscsiadm -m node -T $IQN -p $P -o delete
```
The last command removes the stored node record and its saved password (kubelet logs in on its own with the CHAP secret from Kubernetes). The kubelet then mounts the existing ext4 filesystem and does not reformat it. Do not format while any pod uses the volume.
3. **`open-iscsi` on `k8s12-001`.** The Kubernetes `iscsi` volume plugin calls `iscsiadm` on the node. Check with `ssh <worker> 'command -v iscsiadm'`. If missing, install once with `sudo apt install open-iscsi` (and `sudo systemctl enable --now iscsid`). This is a one-time manual step. Note: `ansible/roles/base` installs it only on hosts that define `iscsi_disks`, which this worker does not.
4. **One NFS dataset** on the HDD TrueNAS NFS server used by other apps: `/mnt/pool0/kubernetes/graylog/archive`. Enable compression (for example `zstd`), set a quota, add a periodic snapshot task, and optionally a replication task to `ritchie`. Allow `10.174.12.176` and `10.174.12.177`. Owner `10001:10001` (see D5).
5. **SSM parameter** `/apps/prod/graylog/configuration` (schema in `design.md`).
6. **DNS:** `graylog.jwfh.ca` resolves where the other `*.jwfh.ca` names do.
7. **Image reachability** from the nodes for `mongo`, `graylog/graylog`, `graylog/graylog-datanode`, `balabit/syslog-ng`, and `busybox`.

The `vm.max_map_count` kernel setting that OpenSearch needs is set by a privileged init container (D13), so no host change is required.

## Risks and decisions needing your confirmation

| # | Risk | Mitigation or default |
| --- | --- | --- |
| K1 | **Shared 128 GiB volume.** Data Node, MongoDB, and the journal share one filesystem. If indices fill it, MongoDB and Graylog stop too. The zvol is 128 GiB. After formatting with no reserved blocks (prerequisite 2) usable space is about 126 GiB. Index ceilings use 100 GiB, MongoDB and the journal about 5 GiB, leaving about 21 GiB (17%) free. | Size-based retention (D18). Raised OpenSearch watermarks (K16). Graylog journal capped at 2 GB. Check usage weekly until you trust the numbers. Log history older than the retention window comes from replay (D14). |
| K2 | **iSCSI is single-node.** The volume attaches only to `k8s12-001`, and all three pods mount it there. Fine today (one worker). Moving to another node means detaching it first. | Accepted. Pods are already pinned by `externalTrafficPolicy: Local`. |
| K3 | **Plain-text syslog** is unencrypted and unauthenticated. | Traffic stays inside LAB/MGMT. Restricted by OPNsense rules. TLS is a later enhancement. |
| K4 | **Single node IP as syslog target.** If `k8s12-001` is down, logs are lost (UDP) or buffered by the sender (TCP). The archive collector shares this failure. You accepted in-cluster. | Accepted. A host-level collector outside the cluster would remove this. |
| K5 | **FortiGate TCP framing.** `reliable` uses RFC 6587 framing, `legacy-reliable` uses newline framing. Graylog's syslog TCP input and syslog-ng expect newline frames by default. Untested with your FortiOS. | Start with UDP, then try `legacy-reliable`. T12 has the test. |
| K12 | **Source volumes are unmeasured.** I have no data on how many HAProxy or Squid lines you produce. I assumed they are smaller than firewall logs (tens to a few hundred MB per day each), which makes 24 GiB per set a long window. | Ceilings in D18 are starting points. T10 reviews real daily growth after a week. The archive keeps everything regardless. |
| K16 | **Watermarks.** OpenSearch's default low watermark is 85% of the disk. On a single node, crossing it blocks creation of new indices, which Graylog does at every rotation, and the flood stage at 95% makes indices read-only. 100 GiB of indices plus MongoDB is about 83% of 126 GiB, too close to 85%. The Data Node accepts `cluster.routing.allocation.disk.watermark.*` overrides from a file (Graylog documents these as allowlisted but "not supported"). A community report says overrides can be reset at cluster join in multi-node clusters. | Override file sets low 90%, high 93%, flood 96% (D19). T6.1 verifies they took effect. Fallback if they do not: cut the ceilings to 90 GiB total (opnsense 28, fortigate 16, haproxy 23, squid 23) and keep the defaults. |
| K13 | **DMZ and VPN zone firewall rules.** `arcee` (DMZ) and `zephyr` (VPN zone) reach LAB through OPNsense. The VPN zone has policy routing toward NordVPN and a rule that rejects tagged sessions trying to leave via WAN. Existing DMZ and VPN rules to LAB are narrow. New pass rules are needed and the VPN one must not be tagged. | Rules in `design.md`. Verify in **Firewall > Log Files > Live View** (T12.3). |
| K14 | **FreeBSD base `syslogd` forwards over UDP only.** HAProxy and Squid logs from `ratchet`, `arcee`, and `zephyr` are therefore UDP. `arcee` and `zephyr` cross a firewall, so drops are possible during bursts. | Acceptable at these volumes. The archive gets the same UDP copy. If loss matters, install `syslog-ng` on those hosts or use HAProxy's own `log tcp@` target (not specified here). |
| K15 | **Squid logs contain browsing URLs.** They are sensitive. | Same trust level as the firewall logs. Keep the `squid_` ceiling small, and be aware the raw archive keeps them indefinitely. Prune `/archive/10.174.3.17/` on a schedule if you prefer. |
| K6 | **Data Node and syslog-ng container UIDs.** Data Node image runs as 999. Whether it works as another UID is not verified. syslog-ng image defaults and non-root operation are not verified. | Use image defaults and chown the volumes (D5). A one-shot job sets directory ownership on the iSCSI volume, so no manual chown is needed there. Pods on the shared volume set no `fsGroup` (D17). |
| K7 | **Second FortiGate.** Only one FortiGate config (`FW-FGT30E-1`) is in the repo. | Apply T12 to each unit with its own source IP and add that IP to the OPNsense rule. |
| K8 | **Graylog 7.2 container details** (Data Node env names, self-signed startup) come from Graylog's compose example and Helm chart, not from running them. | T6 and T7 are the first places this surfaces. |
| K9 | **Replay fidelity.** On replay, `gl2_remote_ip` becomes the replay host and receive-time-only data is lost. Syslog header timestamps are kept (inputs allow date override). FortiGate messages need the pipeline rule that sets time from `date`/`time` fields. | Pipeline rule in design. Acceptance test 8. |
| K10 | **Privileged init container** for `sysctl vm.max_map_count` runs as root with `privileged: true`. It changes a node-wide setting. | Only the init container is privileged. If you prefer, set the sysctl on the host and remove the init container (variable `datanode_sysctl_init`). |
| K11 | **In-tree `iscsi` volume plugin** still exists in Kubernetes 1.33 as far as I know, but is not CSI. The `kubernetes_persistent_volume` Terraform resource has no CHAP fields in its `iscsi` block (checked in the provider source), and the target requires CHAP. | Confirm with `kubectl explain pv.spec.iscsi` (T0.2). Create the PV with `kubernetes_manifest` instead (D13), which supports `chapAuthSession` and `secretRef`. Fallback is `democratic-csi`, out of scope here. |
| K17 | **The zvol is sparse (`refreservation none`).** The 128 GiB is not reserved in pool `st3`. If the pool fills, writes to the volume fail and ext4 may go read-only. | Check `zfs list st3` for at least 128 GiB free plus room for snapshots. Optionally make the zvol thick: `zfs set refreservation=auto st3/volumes/graylog` (reserves space and makes snapshots need extra free space). |
| K18 | **Initiator group 1 is empty, which allows any initiator.** Only CHAP stands between any LAB host and the volume. | Use a long CHAP secret (TrueNAS allows 12 to 16 characters). Optionally set the group's authorized networks to `10.174.12.176/32` on `vite`. |
| K19 | **`volblocksize` is 16K** while ext4 writes in 4K blocks. On SSD this causes some read-modify-write overhead and is acceptable for this volume. It cannot be changed on an existing zvol. | Recreate the zvol with 8K or 4K only if you want to tune this, and do it before formatting (T0.2a). Not required. |

## References

- Graylog Docker install (Data Node): https://go2docs.graylog.org/current/downloading_and_installing_graylog/docker_installation.htm
- Graylog compose example: https://github.com/Graylog2/docker-compose/tree/main/open-core
- Official Helm chart (reference only): https://github.com/Graylog2/graylog-helm
- Graylog 7.0 requires MongoDB 7.0 or later: https://go2docs.graylog.org/current/upgrading_graylog/upgrade_to_graylog_7.0.htm
