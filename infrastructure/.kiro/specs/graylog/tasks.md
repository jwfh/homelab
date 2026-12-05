# Graylog: Tasks

## Development status (updated as code is written)

Written and validated offline (`terragrunt validate` passes for all six modules, `tofu fmt` clean). `terragrunt plan` runs cleanly for `namespace` (2 to add) and `storage` (6 to add) against the live cluster API. Nothing has been applied.

| Area | State |
| --- | --- |
| `apps/graylog` scaffolding, Makefile, `.gitignore`, `config.example.json` | Done |
| Local `config.prod.json` (gitignored) with generated secrets | Done. Needs the CHAP user and secret, and the archive NFS host (T0.1, T0.3). |
| Modules `namespace`, `storage`, `database`, `application`, `archive`, `ingress` | Code done, validated |
| `scripts/replay.py` | Done, tested against a local TCP listener |
| README, HAProxy and Squid role changes, OPNsense/FortiGate procedures | Not started (T8, T11, T12, T12.1 to T12.3, T17) |
| Prerequisites on `vite`, the worker, and TrueNAS HDD node | Yours to do (T0.x) |

Work top to bottom. Each task has a check. IDs map to `requirements.md` (R, K) and `design.md` (D).

Set once per shell (fish): `set -x KUBECONFIG ~/.kube/k3s-config`

## Phase 0: Prerequisites (manual)

- [ ] **T0.1 TrueNAS iSCSI** (R4)
  Done on `vite`: zvol `st3/volumes/graylog` (128 GiB), target `graylog-data-volume`, extent `graylog`, LUN 0, portal `10.174.12.125:3260`, CHAP on. Remaining: (a) get the CHAP user and secret for auth tag 1; (b) add a periodic snapshot task on the zvol (7 daily); (c) check pool free space with `zfs list st3` (K17); (d) optionally restrict the initiator group to `10.174.12.176/32` (K18).
  Check: from `k8s12-001`, `sudo iscsiadm -m discovery -t sendtargets -p 10.174.12.125:3260` lists `iqn.2005-10.org.freenas.ctl:graylog-data-volume` (needs T0.2 first). Discovery needs no CHAP. Login does.

- [ ] **T0.2 Node and API checks**
  1. On `k8s12-001`: `command -v iscsiadm`. If missing: `sudo apt install open-iscsi && sudo systemctl enable --now iscsid`.
  2. `kubectl explain pv.spec.iscsi` returns documentation and lists `chapAuthSession` and `secretRef` (K11). If it does not, stop and revisit D13.
  Check: both commands succeed.

- [ ] **T0.2a Format the LUN** (prerequisite 2)
  Do this after T0.1 and T0.2 (the node needs `iscsiadm`). Follow the command block in `requirements.md` prerequisite 2: set CHAP on the node record, log in, `mkfs.ext4 -m 0`, log out, then delete the node record so the password is not left on disk.
  Check: `sudo tune2fs -l <device> | grep -E 'Reserved block count|Block count'` shows 0 reserved blocks. Log out before continuing.

- [ ] **T0.3 NFS dataset (archive only)**
  On the HDD TrueNAS (not `vite`, which the other apps use for NFS; confirm whether that is `tiny` or `ritchie` and set `nfs.server` to it) create `/mnt/pool0/kubernetes/graylog/archive`. Allow `10.174.12.176` and `10.174.12.177`. Owner `10001:10001`. Enable compression (zstd), set a quota (for example 250G), add a periodic snapshot task, and optionally a replication task to `ritchie`.
  Check: `showmount -e <nfs-server>` lists the path.

- [ ] **T0.4 SSM parameter**
  Build `graylog-config.json` per `design.md` (including the `iscsi` values and the CHAP user and secret) and store at `/apps/prod/graylog/configuration`. Keep the plaintext admin password in your password manager. Delete the local JSON afterwards.
  Check: `aws ssm get-parameter --name /apps/prod/graylog/configuration --with-decryption --profile prod-apps-terraform-deployer --region ca-central-1 --query Parameter.Value --output text | jq 'keys'` shows `app, ingress, iscsi, nfs`.

- [ ] **T0.5 DNS**
  Point `graylog.jwfh.ca` where `jenkins` and `ollama` point.

## Phase 1: Terraform scaffolding and storage

- [ ] **T1 Create `apps/graylog`** (D11)
  Copy `apps/authentik/.gitignore` and `Makefile`. In the Makefile replace "Authentik" with "Graylog" and the module list and dependency text with `namespace, storage, database, application, archive, ingress`. Create `environments/prod/backend.hcl` per `design.md`, the six `environments/prod/<module>/terragrunt.hcl` files, and `src/modules/<module>/` directories.
  Check: `cd apps/graylog && make ENVIRONMENT=prod help` renders.

- [ ] **T2 Namespace module** (R1, R12)
  Check: `apply`. `kubectl get ns prod-graylog` and `kubectl -n prod-graylog get secret graylog-secrets`.

- [ ] **T3 Storage module** (R2, R4, D6, D13)
  Check: `apply`. `kubectl get pv | grep graylog` shows 2 volumes, both `Bound`. `kubectl -n prod-graylog get job volume-init` shows `Complete`, and its logs show no errors.

- [ ] **T3.0 Check the PV spec**
  `kubectl get pv prod-graylog-ssd-pv -o yaml | grep -E 'chapAuth|secretRef|iqn|targetPortal'` shows `chapAuthSession: true`, the secret name, the IQN above, and the portal.

- [ ] **T3.1 iSCSI mount test**
  Run a throwaway pod that mounts `graylog-ssd-pvc`, writes a file, and is deleted:
  `kubectl -n prod-graylog run iscsi-test --rm -it --image=busybox:1.37 --overrides='{"spec":{"nodeName":"k8s12-001.lemarchant.jacobhouse.ca","containers":[{"name":"t","image":"busybox:1.37","command":["sh","-c","touch /d/ok && ls -la /d && df -h /d"],"volumeMounts":[{"name":"d","mountPath":"/d"}]}],"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"graylog-ssd-pvc"}}],"restartPolicy":"Never"}}'`
  Check: it prints the file and an ext4 filesystem of roughly 126 GiB with 0 reserved blocks, with `datanode`, `mongodb`, and `graylog` directories already present (from `volume-init`). If it hangs in `ContainerCreating`, `kubectl describe pod` shows the iSCSI login error (initiator not allowed, wrong IQN, or `iscsiadm` missing). Remove the test file afterwards.

- [ ] **T4 Database module** (R3)
  Check: `kubectl -n prod-graylog get pod mongodb-0` is `Ready`. `kubectl -n prod-graylog exec mongodb-0 -- mongosh --quiet -u graylog -p '<pw>' --authenticationDatabase graylog graylog --eval 'db.runCommand({ping:1})'` returns `ok: 1`. If it crashes on `permission denied` under `/data/db`, fix NFS ownership (T0.3).

## Phase 2: Graylog

- [ ] **T5 Application: secrets and services** (R7, R8, R9)
  Services `graylog`, `graylog-datanode`, `graylog-syslog`. (The `graylog-mongodb-uri` Secret is created by the `database` module in T4.)
  Check: `kubectl -n prod-graylog get svc graylog-syslog` shows NodePorts 31514, 31515, 31516, and 31517 on TCP and UDP. `kubectl -n prod-graylog get svc graylog-syslog -o jsonpath='{.spec.externalTrafficPolicy}'` prints `Local`.

- [ ] **T6 Application: Data Node** (R4, K6, K8, K10)
  Check: `kubectl -n prod-graylog logs graylog-datanode-0 -c <sysctl-init-container>` shows the sysctl applied. Main container logs show OpenSearch starting with no `max virtual memory areas` error and no `permission denied`. Pod `Ready`.

- [ ] **T6.1 Watermark override took effect** (D19, K16)
  Check: `kubectl -n prod-graylog logs graylog-datanode-0 | grep -i -E 'watermark|override'` shows the three values 90%, 93%, 96% (no `85%`/`90%`/`95%` default messages after startup). Graylog's **System > Overview** shows no "disk usage above low watermark" notification. If the values show as the defaults, use the fallback in K16 (ceilings of 90 GiB) before ingesting real traffic.
  If it fails with `permission denied`, check the `datanode` directory is owned by 999:999 (`volume-init`) and the pod sets no `fsGroup`.

- [ ] **T7 Application: Graylog server** (R5, R14)
  Check: `kubectl -n prod-graylog logs graylog-0` ends with `Graylog server up and running`. `kubectl -n prod-graylog port-forward svc/graylog 9000` then `curl -s localhost:9000/api/system/lbstatus` prints `ALIVE`. No preflight banner should appear (D4).

- [ ] **T8 Ingress module and HAProxy** (R6)
  Apply `ingress`. Add the `graylog` backend to `ansible/internal-haproxy.yml` (review the existing uncommitted diff first) and run the existing playbook.
  Check: `curl -skI https://graylog.jwfh.ca` returns `200` or `302`. Log in as `admin`.

- [ ] **T8.1 Plan is clean**
  `make ENVIRONMENT=prod all-plan` reports no changes. If it reports changes on secrets or containers, fix the nondeterminism.

## Phase 3: Raw archive

- [ ] **T9 Archive module** (R10, D14, D15, K6)
  Apply `archive`.
  Check: `kubectl -n prod-graylog get pod syslog-archive-0` is `Ready`. Config check: `kubectl -n prod-graylog exec syslog-archive-0 -- syslog-ng -s -f /config/syslog-ng.conf` prints no errors.
  From a LAB host: `logger -n 10.174.12.176 -P 31520 -T "archive tcp test"` and `logger -n 10.174.12.176 -P 31520 -d "archive udp test"`.
  Then `kubectl -n prod-graylog exec syslog-archive-0 -- sh -c 'ls -R /archive | head; cat /archive/*/*.log'` shows a directory named for the sender's IP and both raw lines including the `<PRI>` prefix. If the lines are missing the `<PRI>`, `no-parse` is not preserving the header. Fix the template before continuing.

- [ ] **T9.1 CronJobs**
  Check: `kubectl -n prod-graylog get cronjob`. Trigger each once: `kubectl -n prod-graylog create job --from=cronjob/mongodump mongodump-test`, then `kubectl -n prod-graylog logs job/mongodump-test` and confirm `/archive/_mongodb/graylog-<date>.archive.gz` exists. For `archive-compress`, `touch -d '3 days ago' /archive/test/old.log` inside the pod, trigger, and confirm it becomes `old.log.gz`. Delete the test files.

## Phase 4: Inputs, streams, retention

- [ ] **T10 Create inputs, index sets, streams** (D8)
  In the UI create the eight inputs in `design.md`. Create four index sets using the budget table in `design.md` (rotate by size 4 GiB, retention `Delete`, 1 shard, 0 replicas): `opnsense_` 8 indices, `fortigate_` 5, `haproxy_` 6, `squid_` 6 (100 GiB total). Create streams `OPNsense`, `FortiGate`, `HAProxy`, `Squid`, assign inputs and index sets, and enable "Remove matches from Default Stream".
  Check: re-run the `logger` tests from T9 against ports `31514` and `31515`. Messages appear in Search. Also send one with `logger -n 10.174.12.176 -P 31514 -T` and confirm `gl2_remote_ip` is the sender's LAB IP, not a node or pod IP (D9).

## Phase 5: Sources

- [ ] **T11 OPNsense forwarding** (R7, R10, acceptance 6)
  On `fw-opn-1` and `fw-opn-2` add both logging targets from `design.md` (UDP first for the Graylog target, TCP for the archive). Check **System > Log Files > General** for errors.
  Check: messages from both firewalls appear in Graylog with the right `source`. Archive directories exist for `10.174.15.253` and `10.174.15.252`. Switch the Graylog target to TCP and confirm messages keep arriving. Enable **Log** on a few rules, confirm `filterlog` messages, then add the filterlog pipeline rule and verify fields in the Pipeline simulator.

- [ ] **T12 FortiGate forwarding** (R8, R10, K5, K7, acceptance 7)
  1. In OPNsense add the aliases and MGMT-to-LAB rule from `design.md` on `fw-opn-1`. Confirm it appears on `fw-opn-2` after sync, or add it. Put it above rule 300.
  2. On the FortiGate: `execute ping-options source 10.174.4.11`, then `execute ping 10.174.12.176`.
  3. Apply `syslogd` and `syslogd2` settings with `mode udp`. Generate events.
  4. Confirm `devname=FW-FGT30E-1` messages in Graylog (`gl2_remote_ip` `10.174.4.11`) and in `/archive/10.174.4.11/`.
  5. Try `set mode legacy-reliable` on both. If lines stay intact in both places, keep it. If merged or truncated, return to `udp`, or try `reliable` and check framing.
  6. Add the FortiGate pipeline rule. Verify that `timestamp` equals the FortiGate's own `date` and `time`.
  7. Repeat for any second FortiGate with its own source IP, and add that IP to the OPNsense rule.

- [ ] **T12.1 HAProxy forwarding** (R15, K14, acceptance 9)
  1. In `ansible/roles/haproxy`, add the two forwarding lines to `syslog.conf.j2`, the variables to `vars/main.yml`, and the `haproxy_forward_logs` switch (design). Confirm `option httplog` is in `haproxy.cfg.j2`.
  2. Run `ansible-playbook -i inventory/hosts.yml internal-haproxy.yml --limit ratchet --check --diff`, review, then run it for real. Repeat for `external-haproxy.yml` with `--limit arcee` after T12.3 step 1.
  3. Check: on `ratchet`, `logger -p local1.info "haproxy forward test"` shows in Graylog under the `HAProxy` stream and as a line in `/archive/10.174.12.16/<date>.log`. Real traffic (load `https://jellyfin.jwfh.ca`) shows parsed fields after you add the grok rule.

- [ ] **T12.2 Squid forwarding** (R16, K14, K15, acceptance 9)
  1. On `zephyr` find the current Squid access log path and confirm `/etc/syslog.conf` includes `/etc/syslog.d`.
  2. In `ansible/roles/squid`, add the two `access_log` lines (keeping the existing file log), the `/etc/syslog.d/graylog.conf` task, and a `restart syslogd` handler. Run `squid.yml --limit zephyr --check --diff`, review, then run it.
  3. Check: browse through the proxy from an allowed client. The request appears in the `Squid` stream and in `/archive/10.174.3.17/`. Add the grok rule and confirm fields.

- [ ] **T12.3 OPNsense rules for `arcee` and `zephyr`** (K13)
  1. Create the aliases and the DMZ and VPN rules from `design.md` on `fw-opn-1`. Confirm they appear on `fw-opn-2` after sync, or add them. Order them above any block or tag rule.
  2. Check: **Firewall > Log Files > Live View** shows the UDP packets from `10.174.8.17` and `10.174.3.17` as passed, and the VPN one is not tagged or routed through NordVPN. If `zephyr` messages do not arrive, look for a reject on the tagged-session rule.

## Phase 6: Verification and handover

- [ ] **T13 Persistence test** (acceptance 4)
  `kubectl -n prod-graylog delete pod graylog-0 graylog-datanode-0 mongodb-0 syslog-archive-0`. After they return, confirm inputs, streams, older messages, and archive files remain. Then watch `df -h` on the SSD volume (`kubectl -n prod-graylog exec graylog-datanode-0 -- df -h /var/lib/graylog-datanode`) for a week. In **System > Indices** compare each of the four sets' daily growth to its ceiling, and move space between sets if one is clearly oversized or starved (keep the total at 100 GiB). If used space passes about 108 GiB, lower the ceilings before the 113 GiB low watermark is reached.

- [ ] **T14 Replay test** (R11, acceptance 8, K9)
  Create `apps/graylog/scripts/replay.py` from `design.md` and make it executable. Create a throwaway index set and stream named `replay-test` fed by a temporary Syslog TCP input on port `1516` (add `1516` to the Graylog container ports and the syslog service temporarily, or reuse a quiet window on `1514`). Replay one hour from yesterday's archive file for one firewall. Compare the message count and a few timestamps to the original in Graylog. Remove the temporary input, stream, and index set afterwards.
  If the timestamps are the replay time instead of the original: for OPNsense confirm "Allow overriding date" is on, and for FortiGate confirm the pipeline rule ran.

- [ ] **T15 Backup and restore**
  Confirm TrueNAS snapshot tasks exist on the archive dataset and on the iSCSI zvol on `vite`. Do one `mongorestore` of last night's dump into a scratch MongoDB to prove it is readable.

- [ ] **T16 Optional alerts and dashboards**
  Event definition for repeated denies from one source. Dashboard for `filterlog` blocks by interface. Add email transport only if you want notifications.

- [ ] **T17 README**
  Write `apps/graylog/README.md` following `apps/ollama/README.md`: overview, architecture, prerequisites, SSM schema, deploy commands, OPNsense and FortiGate procedures, replay procedure, rebuild recipe, troubleshooting, and the K1 to K11 risks.

- [ ] **T18 Commit**
  Commit `apps/graylog`, the `internal-haproxy.yml` change, and any network doc updates as separate commits.

## Troubleshooting quick reference

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Data Node: `max virtual memory areas vm.max_map_count [65530] is too low` | Sysctl init container did not run or was blocked | Check `datanode_sysctl_init` is true and the init container logs. Or set the sysctl on the host. |
| Data Node pod stuck `ContainerCreating` with an iSCSI error | Initiator not allowed, wrong IQN or portal, `iscsiadm` missing | Check the CHAP user and secret in the `graylog-iscsi-chap` Secret against TrueNAS, the IQN, the portal, and the initiator group. `kubectl describe pod`. Re-run T3.1. |
| Data Node, MongoDB, or Graylog: `permission denied` on its data directory | `volume-init` did not run, or a pod sets `fsGroup` | Check the job logs and directory owners (`999` for datanode and mongodb, `1100` for graylog). Remove any `fs_group` from the pod specs. |
| Pods crash with `No space left on device` on the SSD volume | Indices filled the shared volume | Lower retention (fewer or smaller indices), delete old indices in **System > Indices**, then restart the pods |
| Pods `Pending` with unbound PVC | PV/PVC `volume_name` or size mismatch | `kubectl describe pvc`; PV capacity must be at least the claim |
| `permission denied` on `/data/db` or `/archive` | NFS ownership or root squash | Chown datasets to the container UID (T0.3) |
| Graylog UI waits for Data Node | Data Node not registered or different `password_secret` | Check Data Node logs and that both read the same SSM key |
| UI login loops | `GRAYLOG_HTTP_EXTERNAL_URI` differs from public URL | Must be `https://graylog.jwfh.ca/` |
| `gl2_remote_ip` is a node or pod IP | Service not `Local`, or sender targeted `10.174.12.177` | Fix policy and target `10.174.12.176` |
| Archive files empty or lines lack `<PRI>` | syslog-ng parsing despite `no-parse` | Check `flags(no-parse)` and the template (T9) |
| FortiGate logs missing | No route or OPNsense rule | `execute ping-options source 10.174.4.11`, check OPNsense **Firewall > Log Files > Live View** on `lan` |
| Messages dropped at high rate over UDP | Receive buffer | Raise `GRAYLOG_UDP_RECVBUFFER_SIZES` or use TCP |
