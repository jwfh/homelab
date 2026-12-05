#!/usr/bin/env python3
"""Create or update Graylog inputs, index sets, streams and pipelines.

Reads a plan (JSON) written by Ansible and makes Graylog match it through the
REST API. Safe to run repeatedly: existing objects are found by title and
updated only when they differ. Prints "CHANGED" on the last line if anything
was created or updated, and "UNCHANGED" otherwise.

Environment:
    GRAYLOG_ADMIN_PASSWORD   password of the built-in "admin" user
"""
import argparse
import base64
import datetime
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import uuid

INPUT_TYPES = {
    "udp": "org.graylog2.inputs.syslog.udp.SyslogUDPInput",
    "tcp": "org.graylog2.inputs.syslog.tcp.SyslogTCPInput",
}
ROTATION_CLASS = "org.graylog2.indexer.rotation.strategies.SizeBasedRotationStrategy"
ROTATION_CONFIG = "org.graylog2.indexer.rotation.strategies.SizeBasedRotationStrategyConfig"
RETENTION_CLASS = "org.graylog2.indexer.retention.strategies.DeletionRetentionStrategy"
RETENTION_CONFIG = "org.graylog2.indexer.retention.strategies.DeletionRetentionStrategyConfig"
STREAM_RULE_EXACT = 1


class ApiError(Exception):
    pass


class Api:
    def __init__(self, base_url, password):
        self.base = base_url.rstrip("/")
        token = base64.b64encode(f"admin:{password}".encode()).decode()
        self.headers = {
            "Authorization": f"Basic {token}",
            "Accept": "application/json",
            "Content-Type": "application/json",
            "X-Requested-By": "ansible-graylog-provision",
        }

    def request(self, method, path, body=None, expect_json=True):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method, headers=self.headers)
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as err:
            detail = err.read().decode(errors="replace")
            raise ApiError(f"{method} {path} -> HTTP {err.code}: {detail}") from None
        if not raw or not expect_json:
            return None
        return json.loads(raw)

    def get(self, path):
        return self.request("GET", path)

    def post(self, path, body=None, expect_json=True):
        return self.request("POST", path, body, expect_json)

    def put(self, path, body, expect_json=True):
        return self.request("PUT", path, body, expect_json)


def log(message):
    print(message, file=sys.stderr, flush=True)


def wait_ready(api, timeout):
    deadline = time.monotonic() + timeout
    last = ""
    while time.monotonic() < deadline:
        try:
            api.get("/api/system/indices/index_sets?skip=0&limit=1&stats=false")
            return
        except ApiError as err:
            if "HTTP 401" in str(err) or "HTTP 403" in str(err):
                raise SystemExit(f"Graylog rejected the admin credentials: {err}")
            last = str(err)
        except (urllib.error.URLError, ConnectionError, TimeoutError, OSError) as err:
            last = str(err)
        time.sleep(10)
    hint = ""
    if "reset by peer" in last or "Connection refused" in last:
        hint = (
            " (the port is published but Graylog is not answering yet; it usually waits for the"
            " Data Node. Check: docker logs graylog-server; docker logs graylog-datanode)"
        )
    raise SystemExit(f"Graylog API not ready after {timeout}s: {last}{hint}")


def as_list(data, *keys):
    """Graylog returns either a bare list or an object wrapping one."""
    if isinstance(data, list):
        return data
    for key in keys:
        if isinstance(data, dict) and isinstance(data.get(key), list):
            return data[key]
    return []


def by_title(items):
    return {item["title"]: item for item in items}


# ---------------------------------------------------------------------------
# Index sets
# ---------------------------------------------------------------------------

def index_set_body(source):
    return {
        "title": source["title"],
        "description": f"{source['title']} logs",
        "index_prefix": source["name"],
        "index_analyzer": "standard",
        "shards": 1,
        "replicas": 0,
        "rotation_strategy_class": ROTATION_CLASS,
        "rotation_strategy": {"type": ROTATION_CONFIG, "max_size": source["rotation_bytes"]},
        "retention_strategy_class": RETENTION_CLASS,
        "retention_strategy": {"type": RETENTION_CONFIG, "max_number_of_indices": source["max_indices"]},
        "index_optimization_max_num_segments": 1,
        "index_optimization_disabled": False,
        "field_type_refresh_interval": 5000,
        "writable": True,
        "use_legacy_rotation": True,
    }


def ensure_index_set(api, source, existing):
    wanted = index_set_body(source)
    current = existing.get(source["title"])
    if current is None:
        wanted["creation_date"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        created = api.post("/api/system/indices/index_sets", wanted)
        log(f"created index set {source['title']}")
        existing[source["title"]] = created
        return created["id"], True

    differs = (
        current.get("rotation_strategy", {}).get("max_size") != source["rotation_bytes"]
        or current.get("retention_strategy", {}).get("max_number_of_indices") != source["max_indices"]
        or current.get("rotation_strategy_class") != ROTATION_CLASS
        or current.get("retention_strategy_class") != RETENTION_CLASS
    )
    if not differs:
        return current["id"], False

    merged = {**current, **wanted, "id": current["id"], "creation_date": current.get("creation_date")}
    api.put(f"/api/system/indices/index_sets/{current['id']}", merged)
    log(f"updated index set {source['title']}")
    return current["id"], True


FIELD_TYPES = {"string", "string_fts", "long", "double", "date", "boolean", "binary", "geo-point", "ip"}


def ensure_field_types(api, source, index_set_id, index_set):
    """Custom field types for the index set. Graylog applies them from the next rotation."""
    wanted = source.get("field_types") or {}
    for field, kind in wanted.items():
        if kind not in FIELD_TYPES:
            raise SystemExit(f"{source['title']}: field type '{kind}' for {field} is not one of {sorted(FIELD_TYPES)}")
    mappings = (index_set or {}).get("custom_field_mappings")
    current = {m.get("field"): m.get("type") for m in mappings or []}
    missing = {f: k for f, k in wanted.items() if current.get(f) != k}
    if not missing:
        return False
    for field, kind in sorted(missing.items()):
        api.put("/api/system/indices/mappings",
                {"index_sets": [index_set_id], "field": field, "type": kind, "rotate": False})
    log(f"set field types on {source['title']}: {', '.join(sorted(missing))} (used from the next index rotation)")
    # Without custom_field_mappings in the index set response, the change can't be
    # detected, so don't report it as one.
    return mappings is not None


# ---------------------------------------------------------------------------
# Inputs
# ---------------------------------------------------------------------------

def input_configuration(proto, port, timezone):
    # "timezone" is only used for messages that carry no time zone of their own
    # (legacy RFC 3164 senders such as the FortiGate). RFC 5424 messages keep theirs.
    common = {
        "bind_address": "0.0.0.0",
        "port": port,
        "timezone": timezone,
        "number_worker_threads": 2,
        "override_source": None,
        "charset_name": "UTF-8",
        "force_rdns": False,
        "allow_override_date": True,
        "store_full_message": False,
        "expand_structured_data": False,
    }
    if proto == "udp":
        return {**common, "recv_buffer_size": 1048576}
    return {
        **common,
        "recv_buffer_size": 1048576,
        "tls_enable": False,
        "tls_cert_file": "",
        "tls_key_file": "",
        "tls_key_password": "",
        "tls_client_auth": "disabled",
        "tls_client_auth_cert_file": "",
        "tcp_keepalive": False,
        "use_null_delimiter": False,
        "max_message_size": 2097152,
    }


def ensure_input(api, source, proto, existing, timezone):
    title = f"{source['title']} syslog {proto.upper()}"
    body = {
        "title": title,
        "type": INPUT_TYPES[proto],
        "configuration": input_configuration(proto, source["port"], timezone),
        "global": True,
    }
    current = existing.get(title)
    if current is None:
        created = api.post("/api/system/inputs", body)
        log(f"created input {title}")
        return created["id"], True
    attributes = current.get("attributes") or current.get("message_input", {}).get("attributes", {})
    same_port = int(attributes.get("port", source["port"])) == source["port"]
    same_timezone = attributes.get("timezone") == timezone
    if same_port and same_timezone:
        return current["id"], False
    api.put(f"/api/system/inputs/{current['id']}", body)
    log(f"updated input {title}")
    return current["id"], True


# ---------------------------------------------------------------------------
# Streams
# ---------------------------------------------------------------------------

def ensure_stream(api, source, index_set_id, input_ids, existing):
    changed = False
    title = source["title"]
    current = existing.get(title)
    if current is None:
        body = {
            "title": title,
            "description": f"{title} logs",
            "rules": [
                {"field": "gl2_source_input", "type": STREAM_RULE_EXACT, "value": input_id, "inverted": False}
                for input_id in input_ids
            ],
            "matching_type": "OR",
            "remove_matches_from_default_stream": True,
            "index_set_id": index_set_id,
        }
        # Graylog 6 and later wrap new streams in a CreateEntityRequest:
        # {"entity": <stream>, "share_request": <optional>}.
        stream_id = api.post("/api/streams", {"entity": body})["stream_id"]
        log(f"created stream {title}")
        api.post(f"/api/streams/{stream_id}/resume", expect_json=False)
        return stream_id, True

    stream_id = current["id"]
    if current.get("index_set_id") != index_set_id or not current.get("remove_matches_from_default_stream"):
        api.put(
            f"/api/streams/{stream_id}",
            {
                "title": title,
                "description": current.get("description") or f"{title} logs",
                "matching_type": current.get("matching_type", "OR"),
                "remove_matches_from_default_stream": True,
                "index_set_id": index_set_id,
            },
        )
        log(f"updated stream {title}")
        changed = True

    have = {r.get("value") for r in current.get("rules", []) if r.get("field") == "gl2_source_input"}
    for input_id in input_ids:
        if input_id not in have:
            api.post(
                f"/api/streams/{stream_id}/rules",
                {"field": "gl2_source_input", "type": STREAM_RULE_EXACT, "value": input_id, "inverted": False},
            )
            log(f"added input rule to stream {title}")
            changed = True

    if current.get("disabled"):
        api.post(f"/api/streams/{stream_id}/resume", expect_json=False)
        log(f"resumed stream {title}")
        changed = True
    return stream_id, changed


# ---------------------------------------------------------------------------
# Pipelines
# ---------------------------------------------------------------------------

def rule_title(source_text, fallback):
    match = re.search(r'^\s*rule\s+"([^"]+)"', source_text, re.MULTILINE)
    return match.group(1) if match else fallback


def ensure_rule(api, name, rules_dir, existing):
    with open(os.path.join(rules_dir, f"{name}.rule"), encoding="utf-8") as handle:
        text = handle.read()
    title = rule_title(text, name)
    current = existing.get(title)
    body = {"title": title, "description": f"Managed by Ansible ({name})", "source": text}
    if current is None:
        created = api.post("/api/system/pipelines/rule", body)
        log(f"created pipeline rule {title}")
        existing[title] = created
        return title, created["id"], True
    if (current.get("source") or "").strip() == text.strip():
        return title, current["id"], False
    api.put(f"/api/system/pipelines/rule/{current['id']}", body)
    log(f"updated pipeline rule {title}")
    return title, current["id"], True


def pipeline_source(title, staged_titles):
    """staged_titles: list of (stage, rule title). Every stage uses "match pass", so the
    next stage always runs, whether or not a rule in this stage matched."""
    lines = [f'pipeline "{title}"']
    for stage in sorted({s for s, _ in staged_titles}):
        lines.append(f"stage {stage} match pass")
        lines += [f'rule "{t}"' for s, t in staged_titles if s == stage]
    lines.append("end")
    return "\n".join(lines) + "\n"


def rule_entries(source):
    """Rules in the plan are {"name", "stage"}; plain names are accepted as stage 1."""
    out = []
    for rule in source["rules"]:
        if isinstance(rule, str):
            out.append((1, rule))
        else:
            out.append((int(rule.get("stage", 1)), rule["name"]))
    return out


def ensure_pipeline(api, title, staged_titles, existing):
    text = pipeline_source(title, staged_titles)
    body = {"title": title, "description": f"Managed by Ansible ({title})", "source": text}
    current = existing.get(title)
    if current is None:
        created = api.post("/api/system/pipelines/pipeline", body)
        log(f"created pipeline {title}")
        existing[title] = created
        return created["id"], True
    if (current.get("source") or "").strip() == text.strip():
        return current["id"], False
    api.put(f"/api/system/pipelines/pipeline/{current['id']}", body)
    log(f"updated pipeline {title}")
    return current["id"], True


def ensure_connection(api, stream_id, pipeline_id):
    connections = as_list(api.get("/api/system/pipelines/connections"), "connections")
    current = next((c for c in connections if c.get("stream_id") == stream_id), None)
    ids = list(current.get("pipeline_ids", [])) if current else []
    if pipeline_id in ids:
        return False
    ids.append(pipeline_id)
    api.post("/api/system/pipelines/connections/to_stream", {"stream_id": stream_id, "pipeline_ids": ids})
    log(f"connected pipeline to stream {stream_id}")
    return True


# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Dashboards
# ---------------------------------------------------------------------------
# A dashboard in Graylog is a "search" (queries and their search types, which compute the
# data) plus a "view" (widgets, titles and positions). Each widget has one search type.
# The compact spec from the plan is turned into both. The spec hash is kept in the view's
# description, so a dashboard is only rebuilt when its spec changes.

SERIES_RE = re.compile(r"^(count|sum|avg|min|max|card|percentile)\(([^,)]*)(?:,\s*([0-9.]+))?\)$")
SPEC_MARKER = "ansible-spec:"
# Bump when the payloads built from a spec change, so existing dashboards are rebuilt.
BUILDER_VERSION = 3


def new_object_id():
    return os.urandom(12).hex()   # searches need a MongoDB ObjectId


def new_uuid():
    return str(uuid.uuid4())


def series_spec(expr):
    """count() / sum(f) / avg(f) / min(f) / max(f) / card(f) / percentile(f,95)."""
    m = SERIES_RE.match(expr.replace(" ", ""))
    if not m:
        raise SystemExit(f"dashboard series '{expr}' is not understood")
    kind, field, pct = m.group(1), m.group(2) or None, m.group(3)
    spec = {"type": kind, "id": expr.replace(" ", ""), "field": field}
    if kind == "percentile":
        spec["percentile"] = float(pct or 95)
    return spec


def backend_query(text):
    return {"type": "elasticsearch", "query_string": text or ""}


def combined_query(base, extra):
    """Dashboard query AND widget query, either of which may be empty."""
    parts = [f"({q})" for q in (base, extra) if q]
    return " AND ".join(parts)


def widget_parts(w, base_query, stream_id):
    """Return (widget, search_type) for one widget spec.

    Every widget carries the dashboard's base query and stream itself, so it shows the right
    data whatever the dashboard-level search bar holds."""
    wid, stid = new_uuid(), new_uuid()
    query = combined_query(base_query, w.get("query"))
    streams = [stream_id]
    if w.get("type", "aggregation") == "messages":
        fields = w.get("fields", ["timestamp", "source", "message"])
        widget = {
            "id": wid, "type": "messages", "filter": None, "filters": [], "timerange": None,
            "streams": streams, "query": backend_query(query) if query else None,
            "config": {"fields": fields, "show_message_row": False, "show_summary": False,
                       "decorators": [], "sort": [{"type": "pivot", "field": "timestamp", "direction": "Descending"}]},
        }
        search_type = {
            "id": stid, "type": "messages", "name": None, "limit": int(w.get("limit", 150)), "offset": 0,
            "sort": [{"field": "timestamp", "order": "DESC"}], "decorators": [], "filters": [], "streams": streams,
            "filter": None, "timerange": None, "query": backend_query(query) if query else None,
        }
        return widget, search_type

    limit = int(w.get("limit", 15))
    series = w.get("series", ["count()"])
    rows, cols = [], []
    row_groups, col_groups = [], []
    if w.get("time"):
        rows.append({"fields": ["timestamp"], "type": "time",
                     "config": {"interval": {"type": "auto", "scaling": 1.0}}})
        row_groups.append({"type": "time", "fields": ["timestamp"], "interval": {"type": "auto", "scaling": 1.0}})
    if w.get("rows"):
        rows.append({"fields": list(w["rows"]), "type": "values", "config": {"limit": limit, "skip_empty_values": False}})
        row_groups.append({"type": "values", "fields": list(w["rows"]), "limit": limit, "skip_empty_values": False})
    if w.get("columns"):
        col_limit = int(w.get("column_limit", 10))
        cols.append({"fields": list(w["columns"]), "type": "values", "config": {"limit": col_limit, "skip_empty_values": False}})
        col_groups.append({"type": "values", "fields": list(w["columns"]), "limit": col_limit, "skip_empty_values": False})

    sort_cfg, sort_spec = [], []
    if not w.get("time") and w.get("rows"):
        by = w.get("sort", series[0]).replace(" ", "")
        sort_cfg = [{"type": "series", "field": by, "direction": "Descending"}]
        sort_spec = [{"type": "series", "field": by, "direction": "Descending"}]

    viz = w.get("viz", "table")
    # Bar charts are stacked. No rollup: column-grouped widgets show only the per-column
    # values, without the extra total ("rollup") column for each series.
    viz_config = {"barmode": "stack", "axis_type": "linear"} if viz == "bar" else None
    widget = {
        "id": wid, "type": "aggregation", "filter": None, "filters": [], "timerange": None,
        "streams": streams, "query": backend_query(query) if query else None,
        "config": {
            "row_pivots": rows, "column_pivots": cols,
            "series": [{"config": {"name": None}, "function": s.replace(" ", "")} for s in series],
            "sort": sort_cfg, "visualization": viz, "visualization_config": viz_config,
            "formatting_settings": None, "rollup": False, "event_annotation": False,
        },
    }
    search_type = {
        "id": stid, "type": "pivot", "name": "chart", "row_groups": row_groups, "column_groups": col_groups,
        "series": [series_spec(s) for s in series], "sort": sort_spec, "rollup": False,
        "filter": None, "filters": [], "streams": streams, "timerange": None,
        "query": backend_query(query) if query else None,
    }
    return widget, search_type


def dashboard_payloads(spec, stream_id):
    """Build the search and the view for one dashboard spec."""
    query_id = new_uuid()
    widgets, search_types, titles, mapping, positions = [], [], {}, {}, {}
    for w in spec["widgets"]:
        widget, search_type = widget_parts(w, spec.get("query", ""), stream_id)
        widgets.append(widget)
        search_types.append(search_type)
        titles[widget["id"]] = w["title"]
        mapping[widget["id"]] = [search_type["id"]]
        col, row, width, height = w["pos"]
        positions[widget["id"]] = {"col": col, "row": row, "width": width, "height": height}

    search = {
        "id": new_object_id(),
        "queries": [{
            "id": query_id,
            "timerange": {"type": "relative", "range": int(spec.get("range_seconds", 86400))},
            "filter": {"type": "or", "filters": [{"type": "stream", "id": stream_id}]},
            "filters": [],
            "query": backend_query(spec.get("query", "")),
            "search_types": search_types,
        }],
        "parameters": [],
    }
    state = {
        "selected_fields": None, "static_message_list_id": None,
        "titles": {"widget": titles, "tab": {"title": spec.get("tab", "Overview")}},
        "widgets": widgets, "widget_mapping": mapping, "positions": positions,
        "formatting": {"highlighting": []}, "display_mode_settings": {"positions": {}},
    }
    return search, query_id, state


def spec_hash(spec, stream_id):
    blob = json.dumps({"spec": spec, "stream": stream_id, "builder": BUILDER_VERSION}, sort_keys=True).encode()
    return hashlib.sha256(blob).hexdigest()[:16]


def existing_dashboards(api):
    data = api.get("/api/views?page=1&per_page=500&sort=title&order=asc")
    views = as_list(data, "views", "elements")
    return {v["title"]: v for v in views if v.get("type") == "DASHBOARD"}


def ensure_dashboard(api, spec, stream_id, existing):
    title = spec["title"]
    digest = spec_hash(spec, stream_id)
    description = f"{spec.get('description', '')}\nManaged by Ansible (roles/graylog). {SPEC_MARKER}{digest}".strip()
    current = existing.get(title)
    if current is None:
        # A renamed dashboard keeps its id: find it under an earlier title.
        current = next((existing[t] for t in spec.get("previous_titles", []) if t in existing), None)
    if current is not None and f"{SPEC_MARKER}{digest}" in (current.get("description") or ""):
        return False

    search, query_id, state = dashboard_payloads(spec, stream_id)
    created_search = api.post("/api/views/search", search)
    view = {
        "type": "DASHBOARD", "title": title, "summary": spec.get("summary", ""),
        "description": description, "search_id": created_search.get("id", search["id"]),
        "properties": [], "requires": {}, "state": {query_id: state},
    }
    if current is None:
        api.post("/api/views", {"entity": view})
        log(f"created dashboard {title}")
    else:
        view["id"] = current["id"]
        api.put(f"/api/views/{current['id']}", {"entity": view})
        log(f"updated dashboard {title}")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--plan", required=True, help="JSON plan written by Ansible")
    parser.add_argument("--url", default="http://127.0.0.1:9000")
    parser.add_argument("--timeout", type=int, default=900, help="Seconds to wait for the API")
    args = parser.parse_args()

    password = os.environ.get("GRAYLOG_ADMIN_PASSWORD")
    if not password:
        raise SystemExit("GRAYLOG_ADMIN_PASSWORD is not set")
    with open(args.plan, encoding="utf-8") as handle:
        plan = json.load(handle)

    api = Api(args.url, password)
    wait_ready(api, args.timeout)

    changed = False
    index_sets = by_title(as_list(api.get("/api/system/indices/index_sets?skip=0&limit=0&stats=false"), "index_sets"))
    inputs = by_title(as_list(api.get("/api/system/inputs"), "inputs"))
    streams = by_title(as_list(api.get("/api/streams"), "streams"))
    rules = by_title(as_list(api.get("/api/system/pipelines/rule"), "rules"))
    pipelines = by_title(as_list(api.get("/api/system/pipelines/pipeline"), "pipelines"))

    stream_ids = {}
    for source in plan["sources"]:
        index_set_id, c1 = ensure_index_set(api, source, index_sets)
        changed |= ensure_field_types(api, source, index_set_id, index_sets.get(source["title"]))
        input_ids = []
        for proto in ("udp", "tcp"):
            input_id, c2 = ensure_input(api, source, proto, inputs, plan.get("timezone", "NotSet"))
            input_ids.append(input_id)
            changed |= c2
        stream_id, c3 = ensure_stream(api, source, index_set_id, input_ids, streams)
        stream_ids[source["name"]] = stream_id
        titles = []
        for stage, name in rule_entries(source):
            title, _rule_id, c4 = ensure_rule(api, name, plan["rules_dir"], rules)
            titles.append((stage, title))
            changed |= c4
        pipeline_id, c5 = ensure_pipeline(api, source["title"], titles, pipelines)
        c6 = ensure_connection(api, stream_id, pipeline_id)
        changed |= c1 | c3 | c5 | c6

    if plan.get("dashboards"):
        dashboards = existing_dashboards(api)
        for spec in plan["dashboards"]:
            if spec["stream"] not in stream_ids:
                raise SystemExit(f"dashboard '{spec['title']}' uses unknown stream '{spec['stream']}'")
            changed |= ensure_dashboard(api, spec, stream_ids[spec["stream"]], dashboards)

    print("CHANGED" if changed else "UNCHANGED")


if __name__ == "__main__":
    try:
        main()
    except ApiError as err:
        print(f"ERROR: {err}", file=sys.stderr)
        sys.exit(1)
