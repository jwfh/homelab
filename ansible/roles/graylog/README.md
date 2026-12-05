# graylog role

Installs Graylog Open on one Debian VM (`atlantis`, `10.174.12.49`) with Docker Compose. It collects syslog from OPNsense, the FortiGate, HAProxy and Squid, and keeps a raw, replayable copy of every message.

Run it with `ansible-playbook -i inventory/hosts.yml graylog.yml`.

## What it sets up

| Layer | Details |
| --- | --- |
| System | Debian 13 required. Packages `lvm2 xfsprogs chrony jq unattended-upgrades` and Docker with Compose v2. Sysctls `vm.max_map_count=262144`, `vm.swappiness=1`, larger UDP receive buffers. Automatic security updates, no automatic reboot. Weekly `fstrim`. |
| Log disk | The one unused disk of about 512 GB becomes a volume group `vg_graylog` with two XFS volumes: `archive` 40 GB at `/srv/graylog-archive` (raw syslog and MongoDB dumps until they are copied to NFS) and `data` with all the rest, about 470 GB, at `/srv/graylog` (indices, MongoDB, journal). No space is left unallocated. |
| Containers | `/opt/graylog/docker-compose.yml`: MongoDB 7.0, Graylog Data Node 7.2, Graylog 7.2, and a syslog-ng archive receiver. Started at boot by `graylog-stack.service`. |
| Maintenance | Systemd timers: `graylog-archive-compress` (03:00, gzips archive files older than 25 hours), `graylog-mongodump` (03:30) and `graylog-archive-offsite` (04:00, copies finished files to the NFS share and removes local files older than 30 days). `graylog-replay` helper in `/usr/local/sbin`. |
| Graylog content | Inputs, index sets, streams and pipelines are created through the API (see below). |

### Ports on atlantis

| Port | Protocol | Purpose |
| --- | --- | --- |
| 22 | TCP | SSH |
| 9000 | TCP | Web UI and API. HAProxy `ratchet` forwards `https://graylog.jwfh.ca` here. |
| 1514 | TCP, UDP | OPNsense syslog input |
| 1515 | TCP, UDP | FortiGate syslog input |
| 1516 | TCP, UDP | HAProxy syslog input |
| 1517 | TCP, UDP | Squid syslog input |
| 1520 | TCP, UDP | Raw archive receiver (every source also sends here) |

MongoDB and the Data Node are not published. They are only reachable inside the Docker network.

## VM sizing

The disks are 64 GB (OS) and 512 GB (logs). The defaults are sized for 8 GiB of RAM and 4 vCPU: OpenSearch heap 2 GB, Data Node process 768 MB, Graylog heap 1 GB, MongoDB cache 512 MB. The rest is JVM overhead and the file cache OpenSearch depends on. No swap is needed. The playbook stops early if the VM has less than `graylog_min_memory_mb` (7,500 MB). With more RAM, raise `graylog_datanode_heap` (at most half the RAM) and `graylog_min_memory_mb`. Proxmox CPU type must be `host` (or another type that exposes AVX), because MongoDB 7 needs AVX.

## Before the first run

1. Install Debian 13 on the 64 GB disk. Then create the `skylord` user (the inventory's `ansible_user`) with `ansible/bootstrap/bootstrap-skylord.sh`. Copy it to the host, and as root run `sh bootstrap-skylord.sh /path/to/lemarchant.pub` (or pass the key text). It creates uid/gid 120417, adds `users` and `sudo`, installs your public key, and adds a sudo rule so Ansible can become root. It also installs `sudo`, `python3` and `openssh-server` if they are missing.
2. Attach the 512 GB disk. Leave it blank (no partitions, no filesystem). The role refuses to touch a disk that has any, and stops if it does not find exactly one blank disk between 400 and 700 GiB. To pick a disk by hand set `graylog_data_device: /dev/sdb` in `inventory/host_variables/10.174.12.49.yml`.
3. Give `atlantis` a DHCP/dnsmasq reservation or static address `10.174.12.49` and a DNS name (`atlantis.lemarchant.jacobhouse.ca`) on OPNsense. That is not managed by Ansible.
4. Create the NFS export for the off-site copy on `tiny`: `/mnt/st1/backup/logs/graylog-archive`, owned by the `backup` user (uid 34), writable from `10.174.12.49`. Set `graylog_archive_offsite_enabled: false` to skip it.
5. Create the configuration (next section).

## Configuration

The role reads one JSON document. Whichever of these exists first is used:

1. `inventory/graylog-configuration.local.json` on the controller. It is gitignored. Use it while developing.
2. The SSM parameter `/homelab/lemarchant/graylog-configuration` (SecureString), read with the same profile as the other roles.

```json
{
  "domain_name": "graylog.jwfh.ca",
  "timezone": "America/St_Johns",
  "password_secret": "<64 or more letters and digits>",
  "admin_password": "<12 or more characters>",
  "mongodb_root_password": "<letters and digits>",
  "mongodb_graylog_password": "<letters and digits>"
}
```

`password_secret` encrypts values stored in Graylog and must never change after the first start. Generate the random values from `/dev/urandom`:

```bash
LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 96; echo
```

To move the local file into SSM and stop using it:

```bash
aws ssm put-parameter --name /homelab/lemarchant/graylog-configuration --type SecureString \
  --value file://inventory/graylog-configuration.local.json \
  --profile lemarchant-ssm-reader --region ca-central-1   # use a profile with write access
rm inventory/graylog-configuration.local.json
```

## Running

```bash
cd ansible
ansible-playbook -i inventory/hosts.yml graylog.yml --check --diff     # review first
ansible-playbook -i inventory/hosts.yml graylog.yml
```

Tags: `graylog_config`, `graylog_system`, `graylog_storage`, `graylog_compose`, `graylog_timers`, `graylog_provision`. The provisioning step waits for Graylog to come up, so the first run takes several minutes.

Log in at `https://graylog.jwfh.ca` (after the HAProxy playbook has run) or `http://10.174.12.49:9000` as `admin` with `admin_password`.

HAProxy: run `ansible-playbook -i inventory/hosts.yml internal-haproxy.yml` after atlantis is up. The `graylog` backend there uses the address `10.174.12.49` on purpose, because HAProxy will not start if a server name does not resolve. Review `git diff internal-haproxy.yml` first: the file has other uncommitted changes.

## What the provisioning creates

For each entry in `graylog_sources` (OPNsense, FortiGate, HAProxy, Squid):

- Syslog UDP and TCP inputs on the source's port.
- An index set with 1 shard, 0 replicas, rotation at 10 GiB and deletion of the oldest indices past `max_indices`.
- A stream that matches the two inputs and removes matches from the default stream.
- A pipeline with a parsing rule, connected to the stream. Rules: OPNsense `filterlog` fields, FortiGate `key=value` with the device's own timestamp, HAProxy HTTP log fields, Squid access log fields.

Index budget: OPNsense 12 x 10 = 120 GiB, FortiGate 7 x 10 = 70, HAProxy 8 x 10 = 80, Squid 8 x 10 = 80. That is 350 GiB of the roughly 470 GiB data volume, about 75% with MongoDB and the journal, in 35 shards. A 2 GB OpenSearch heap handles about 40 shards, so with this heap, add space with larger indices rather than more of them. This stays below OpenSearch's default 85% low watermark. Change `graylog_sources` to rebalance, and read **System > Indices** after a week to see real growth.

The script is `files/graylog_provision.py`. It is written for the Graylog REST API as documented for 6.x and 7.x and was tested against a stand-in API, not a live Graylog 7.2. If a step fails, the error shows the API's reply. Fix it and re-run with `--tags graylog_provision`. Set `graylog_provision: false` to skip it and create the objects by hand.

## Extracted fields

Pipelines run in stages, all with `match pass` so every stage runs: stage 0 drops noise, stage 1 extracts the common fields, and later stages use those fields to pick the right parser.

**OPNsense `filterlog`** (firewall rule matches):

| Field | Example | Stage |
| --- | --- | --- |
| `fw_rule_number`, `fw_tracker` | `173`, `1232f88e...` (OPNsense rule ID) | 1 |
| `fw_interface`, `fw_reason`, `fw_action`, `fw_direction` | `ixl0_vlan10`, `match`, `pass`, `out` | 1 |
| `fw_ip_version` | `4` or `6` | 1 |
| `source_ip`, `destination_ip` | `10.174.8.17`, `10.174.12.67` | 2 |
| `network_transport`, `fw_protocol_id` | `tcp`, `6` | 2 |
| `fw_ttl`, `fw_ip_length`, `fw_ip_flags` (IPv4 only) | `63`, `60`, `DF` | 2 |
| `source_port`, `destination_port`, `fw_data_length` | `10328`, `8080`, `0` (TCP and UDP) | 3 |
| `fw_tcp_flags`, `fw_tcp_window` | `S`, `65535` (TCP) | 3 |
| `fw_icmp_type` | `request` (ICMP over IPv4) | 3 |

Ports, lengths, TTL and window are numbers, so range searches like `destination_port:[1 TO 1023]` work.

**OPNsense `unbound`** (DNS resolver):

| Field | Example | Lines |
| --- | --- | --- |
| `unbound_level`, `unbound_text`, `unbound_thread` | `info`, `10.174.4.12 pbs... A IN`, `5` | all |
| `unbound_event` | `query` or `reply` | queries and replies |
| `source_ip` | `10.174.4.12` (the client) | queries and replies |
| `dns_query`, `dns_query_type`, `dns_query_class` | `pbs.lemarchant.jacobhouse.ca`, `A`, `IN` | queries and replies |
| `dns_response_code`, `dns_response_time`, `dns_cached`, `dns_response_size` | `NOERROR`, `0.000123` (seconds), `1`, `61` | replies (Log Replies) |
| `dns_domain` | `example.com` (last two labels of `dns_query`; `example.co.uk` gives `co.uk`) | queries and replies |

**OPNsense interface names.** `fw_interface_name` (filterlog) and `dhcp_interface_name` (DHCP) hold the OPNsense interface name for the device, for example `ixl0_vlan30` -> `WORK`. The mapping is `graylog_opnsense_interface_names` in `defaults/main.yml`, taken from the configs in `network/`. It lists both `ixl0_vlanN` (fw-opn-1) and `lagg0_vlanN` (fw-opn-2). Update it when interfaces are renamed or added. Unknown devices keep the device name.

**OPNsense `dnsmasq-dhcp`** (DHCP server):

| Field | Example | Lines |
| --- | --- | --- |
| `dhcp_event`, `dhcp_interface`, `dhcp_interface_name` | `DHCPACK`, `lagg0_vlan60`, `USR` | all DHCP messages |
| `dhcp_ip`, `dhcp_mac` | `10.174.0.24`, `58:10:31:f3:4b:31` (lowercase) | messages with an address; `dhcp_mac` also on DISCOVER |
| `dhcp_hostname` | `slate` | DHCPACK when the client sent a name |
| `dhcp_reason` | `wrong network` | DHCPNAK and DHCPDECLINE |

`source_ip` has the same meaning for firewall and DNS messages, so `source_ip:10.174.13.1` finds both. `dns_query` is lowercase without the trailing dot.

New fields appear only on messages received after the rules are updated. Fields already in an index keep the type they were first stored with until the index rotates.

## Dashboards

The provisioning step also builds six dashboards from `graylog_dashboards` in `defaults/main.yml`:

| Dashboard | Widgets |
| --- | --- |
| DNS queries (Unbound) | queries over time; most requested names and domains; most active clients (with how many different names each queried); query types; names per client; failed lookups (needs Log Replies on OPNsense); Unbound warnings and errors; recent queries |
| Web traffic (HAProxy) | requests per site over time; busiest sites (requests, bytes, distinct clients); most active clients across all sites; clients per site; status codes; 5xx over time per site; slowest sites (95th percentile and average total time); share through Cloudflare; recent 4xx and 5xx; an **Internet** section (requests per site over time, by site, most active clients, recent requests) limited to `haproxy_via_cloudflare:true`, that is requests with a real `CF-Connecting-IP` on either proxy |
| Proxy traffic (Squid) | requests over time; most visited sites; most active clients; sites per client; results (`TCP_MISS`, `TCP_TUNNEL`, `TCP_DENIED`, ...); denied requests |
| Firewall (OPNsense filterlog) | events over time by action; actions; protocols; blocks by interface and direction; most blocked sources, destination ports and conversations; rules hit (number, tracker, interface, action); most active passed sources and destinations; recent blocks |
| DHCP (OPNsense dnsmasq) | DHCP messages over time by type; message types; leases by interface; which firewall answered; clients from ACKs (host name, MAC, address, interface); most frequent requesters; clients with more than one address; NAK and DECLINE problems; recent DHCP messages |
| FortiGate firewalls | events over time by type; firewalls; levels; log types by firewall and VDOM; a **Traffic** section (sessions over time by action, top sources and destinations, interface pairs, policies hit, applications, destination countries, recent denies); an **Events** section (admin and user activity, VPN tunnels, warnings and errors). Per-firewall widgets group or list by `devname` (FW-FGT60E-1, FW-FGT30E-1). Field names are FortiOS's own (`srcip`, `dstip`, `vd`, ...). The security-profile (UTM) widgets were left out because no firewall logs UTM events yet |

Bar charts are stacked, and no widget shows rollup (total) columns. Every widget carries its dashboard's base query and stream itself, so it only shows that dashboard's data (for example only `filterlog` lines on the firewall dashboard) whatever is typed in the search bar.

**Filtering by client or site.** Graylog Open has no dashboard parameters (that is an Enterprise feature), but every dashboard has a search bar that filters all its widgets. Add for example `AND source_ip:10.174.13.1` on the DNS dashboard to see only what that client queried, or `AND http_host:go.jwfh.ca` on the HAProxy dashboard. Clicking a value in any widget and choosing **Add to query** does the same.

**Changing them.** Edit `graylog_dashboards` (copy the list into `inventory/host_variables/10.174.12.49.yml` to override it) and run `--tags graylog_provision`. Each widget is one line: a title, a position `[column, row, width, height]` on a 12-column grid, and what to group and count (see the comments above the list). To rename a dashboard, change `title` and list the old one under `previous_titles`, so the existing dashboard is renamed in place and no copy is left behind. A dashboard is rebuilt only when its spec changes: the spec hash is stored in its description. Changes made in the UI to a managed dashboard are lost the next time its spec changes, so save UI experiments as a copy. Set `graylog_dashboards_enabled: false` to stop managing them.

The dashboards use fields from the parsing rules: `dns_query`, `dns_domain` and `source_ip` (Unbound), `http_host` and `client_ip` (HAProxy), `http_host` and `source_ip` (Squid), and the FortiOS key=value fields (FortiGate). Widgets only fill in for messages received after those rules were added.

**Number fields on FortiGate.** `key_value()` returns strings, so byte counts, ports and policy IDs would be stored as text and `sum()` would fail. The `field_types` list on the FortiGate source sets them to `long` on the index set. Graylog uses custom field types from the next index rotation, so after the first run rotate the FortiGate index once (System → Indices → FortiGate → Maintenance → Rotate active write index).

## Dropping noisy messages

Each source in `graylog_sources` can have a `drop` list. Every entry becomes a pipeline rule that calls `drop_message()`, so matching messages are discarded before they are stored or indexed. The raw archive still has them, because it receives its own copy. The default drops only Unbound's query lines from `10.174.13.1` for `postgres.lemarchant.jacobhouse.ca`:

```yaml
    drop:
      - name: unbound_postgres_lookups
        description: Unbound queries from 10.174.13.1 for postgres.lemarchant.jacobhouse.ca
        when: >-
          to_string($message.application_name) == "unbound" &&
          regex("^\\[[0-9]+:[0-9]+\\] info: 10\\.174\\.13\\.1 postgres\\.lemarchant\\.jacobhouse\\.ca\\. [A-Z0-9]+ IN$", to_string($message.message)).matches == true
```

`when` is a condition in Graylog's pipeline rule language, and `regex()` uses Java regular expressions. Always write `regex(...).matches == true`: without the comparison, Graylog's rule checker rejects the rule with "Incompatible types ... Boolean <=> Object". Inside a `>-` block, write `\\` for each backslash the regex needs (for example `\\.` for a literal dot), and none in front of the parentheses of a group, because the rule language unescapes string literals once. To add another filter, add an entry with its own `name`. To change filters, override the whole `graylog_sources` list in `inventory/host_variables/10.174.12.49.yml` and run `--tags graylog_provision`. Try a condition first in **System > Pipelines > Simulator** with a real message.

Removing an entry takes its rule out of the pipeline on the next run, so it stops dropping. The rule itself stays listed under **System > Pipelines > Manage rules** until you delete it there.

## Sending logs to Graylog

Every source sends to the Graylog input and also to the archive port, both on `10.174.12.49`.

### OPNsense (both units)

**System > Settings > Logging > Targets > Add**, twice:

| Field | Graylog | Archive |
| --- | --- | --- |
| Transport | `TCP(4)` (use `UDP(4)` first to test) | `TCP(4)` |
| Applications | empty (all) | empty (all) |
| Levels | `info` and above | `info` and above |
| Hostname | `10.174.12.49` | `10.174.12.49` |
| Port | `1514` | `1520` |
| RFC5424 | on | on |

In **Applications**, leaving the list empty sends everything. If you pick applications, include `dnsmasq-dhcp` for DHCP: `dnsmasq` alone only covers the DNS side. No firewall rule is needed (OPNsense sends from its own LAB address on the same subnet). Check whether your HA sync copies logging targets, and configure `fw-opn-2` if not. `filterlog` only has messages from rules with **Log** enabled.

### FortiGate

```
config log syslogd setting
    set status enable
    set server "10.174.12.49"
    set mode udp
    set port 1515
    set facility local7
    set source-ip "10.174.4.11"
    set format default
end
config log syslogd2 setting
    set status enable
    set server "10.174.12.49"
    set mode udp
    set port 1520
    set facility local7
    set source-ip "10.174.4.11"
    set format default
end
```

Start with UDP. Then try `set mode legacy-reliable` and check that lines arrive whole in both places (FortiGate TCP framing was not tested against Graylog). Key names differ across FortiOS versions. Check with `show full-configuration` inside the section.

OPNsense rule (on `lan`, the MGMT interface, above rule 300): pass TCP and UDP from `10.174.4.11` to `10.174.12.49` ports `1515,1520`.

### HAProxy (`ratchet`, `arcee`) and Squid (`zephyr`)

The `haproxy` and `squid` roles can forward their logs. They are off by default so running them changes nothing until atlantis is up. Turn them on in the inventory, for example under the `internal_haproxy`, `external_haproxy` and `squid` groups:

```yaml
vars:
  haproxy_forward_logs: true      # internal_haproxy, external_haproxy
  squid_forward_logs: true        # squid
```

`graylog_syslog_host` (`10.174.12.49`) is set once for the whole site in `inventory/hosts.yml`. FreeBSD's `syslogd` forwards over UDP only. The HAProxy and Squid playbooks set `syslogd_output_format: rfc5424` (`syslogd -O rfc5424`, see `roles/base/tasks/syslogd.yml`), so messages carry the hostname and a timestamp with time zone. The local files under `/var/log` use that format too. All syslog inputs also have their default time zone set to the configured `timezone`, which only applies to senders that send none, such as the FortiGate. Details:

- HAProxy: `local0` and `local1` go to ports 1516 and 1520 through `/etc/syslog.conf`. The parsing rules use plain regular expressions (no grok patterns) and handle both the default `httplog` format and the Cloudflare prefix (`<CF-Connecting-IP>/` or `-/`) set by `haproxy_is_external`. Fields: `source_ip`, `source_port`, `haproxy_frontend`, `haproxy_backend`, `haproxy_server`, `haproxy_time_*` (ms), `http_status_code`, `http_bytes`, `haproxy_termination_state`, `http_request`, `http_method`, `http_url`, `http_version`, and `http_host` (the site, from the `Host` header that the `haproxy` role now captures, or from the URL on older lines). `client_ip` is always the real client: the `CF-Connecting-IP` value for requests through Cloudflare, otherwise (`-` or no prefix) the connecting address. `haproxy_via_cloudflare` is true or false, and `source_ip` stays the connecting address (a Cloudflare edge for external requests).
- Squid: the role adds `access_log stdio:<file> squid` and `access_log syslog:local2.info squid` to `squid.conf`, and `/etc/syslog.d/graylog.conf`. Confirm the access log path on the host first (`squid_access_log_file`, default `/var/squid/logs/access.log`), because declaring any `access_log` replaces Squid's default.
- OPNsense rules: `arcee` (DMZ, `10.174.8.17`) to `10.174.12.49` UDP `1516,1520`. `zephyr` (VPN zone, `10.174.3.17`) to `10.174.12.49` UDP `1517,1520`. The VPN zone has policy routing toward NordVPN, so do not tag or route that rule. `ratchet` is on the same subnet and needs no rule.

## Archive, off-site copy and replay

Raw messages are in `/srv/graylog-archive/<sender-ip>/<YYYY-MM-DD>.log`, gzipped after about a day. MongoDB dumps are in `/srv/graylog-archive/_mongodb/`. All of it is owned by uid 34 (`backup`), the same owner as the NFS export.

Off-site copy (`graylog-archive-offsite`, every night at 04:00, after the gzip and dump jobs):

1. It checks that `/mnt/st1/backup/logs/graylog-archive` really is an NFS mount of `tiny:/mnt/st1/backup/logs/graylog-archive` (the same path on both machines). If not, it stops without copying or removing anything.
2. It copies only finished files (`*.gz`: gzipped logs and dumps) with `rsync`. Today's open `.log` files are never copied.
3. It then removes local `*.gz` files older than 30 days (`graylog_archive_local_retention_days`), but only when a file of the same name and size exists on the share. If the copy failed, nothing is removed.
4. Nothing is ever removed or overwritten with older data on the share. There is no clean-up there.

The mount is `rw,hard,noatime,_netdev,nofail` in `/etc/fstab`, so a missing share does not stop the VM from booting. With `hard`, a job can wait if the NFS server goes down. The service stops itself after 6 hours.

To replay into an empty or rebuilt Graylog, on atlantis:

```bash
for d in 2026-12-01 2026-12-02; do
  zcat -f /srv/graylog-archive/10.174.15.253/$d.log* 2>/dev/null
done | sudo graylog-replay 127.0.0.1 1514 --proto tcp --rate 500
```

Files older than 30 days are only on the share. For those, copy them back from `/mnt/st1/backup/logs/graylog-archive/<sender-ip>/` and replay from there. Use the input port that matches the source (1514 OPNsense, 1515 FortiGate, 1516 HAProxy, 1517 Squid). Do not replay on top of existing data. Header timestamps are kept. `gl2_remote_ip` becomes the address the replay connects from, and FortiGate times come from the message body through the pipeline rule.

## Operations

- **Status:** `systemctl status graylog-stack`, `docker compose -f /opt/graylog/docker-compose.yml ps`, `docker logs graylog-server`.
- **Disk use:** `df -h /srv/graylog /srv/graylog-archive`, and **System > Indices** in the UI.
- **Grow the disk:** extend the VM disk, then on the host run `pvresize /dev/sda` and re-run the playbook. The `data` volume takes the new space and the playbook runs `xfs_growfs`. To give the archive more room instead, `lvextend -L +10G /dev/vg_graylog/archive && xfs_growfs /srv/graylog-archive` first. XFS cannot be shrunk.
- **Upgrade Graylog:** change `graylog_image_tag` and `graylog_datanode_image_tag` together (same minor version), snapshot the VM, run the playbook.
- **Backup:** back up the whole VM (both disks) with Proxmox Backup Server. MongoDB dumps are also on the archive volume. The SSM parameter (or your copy of the JSON) is needed to read restored data, because of `password_secret`.
- **Watermarks:** the default sizing needs no override. If you raise the index budget close to the data volume size, set `graylog_datanode_watermarks` (see `defaults/main.yml`).

## Not included

- A host firewall. Docker publishes ports through its own iptables rules, which a simple `ufw` or `nftables` input policy does not filter. Access is limited by the OPNsense zone rules for now.
- Syslog over TLS.
- Alerts.
