"""End-to-end smoke test for a running planner-api: /health, /ready, /v1/search-tables, /v1/search-columns.

Only the search endpoints are exercised (no LLM / generate-sql). Stdlib only, so it runs
anywhere (host, CI, or inside the container).

    python e2e_search.py                                  # http://127.0.0.1:8061
    python e2e_search.py --base-url http://host:8061
    python e2e_search.py --query "rekening dormant" --k 5

Exit code 0 = all checks passed, 1 = at least one failed.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.request

TABLE_KEYS = {"table_name", "source_schema", "domain_tags", "n_columns",
              "table_description", "score"}
COLUMN_KEYS = {"table_name", "field_name", "business_title", "data_type",
               "description", "score"}

_results: list[tuple[str, bool, str]] = []


def call(base: str, method: str, path: str, body: dict | None = None,
         timeout: float = 60.0) -> tuple[int, dict, dict]:
    """Return (http_status, json_body, headers); never raises on HTTP errors."""
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}"), dict(r.headers)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw or b"{}"), dict(e.headers)
        except ValueError:
            return e.code, {"raw": raw.decode(errors="replace")}, dict(e.headers)


def check(name: str, ok: bool, detail: str = "") -> bool:
    _results.append((name, ok, detail))
    print(f"  [{'PASS' if ok else 'FAIL'}] {name}" + (f"  ({detail})" if detail else ""))
    return ok


def wait_until_up(base: str, wait: float) -> bool:
    deadline = time.time() + wait
    while True:
        try:
            if call(base, "GET", "/health", timeout=5)[0] == 200:
                return True
        except OSError:
            pass
        if time.time() >= deadline:
            return False
        time.sleep(3)


def envelope_ok(name: str, status: int, body: dict) -> list | None:
    """Assert the success envelope; return result list or None."""
    good = (status == 200 and body.get("status_code") == 200
            and body.get("response_code") == "succeeded")
    check(f"{name}: success envelope", good,
          f"http={status} status_code={body.get('status_code')} "
          f"response_code={body.get('response_code')} err={body.get('error_message')}")
    if not good:
        return None
    data = body.get("data") or {}
    check(f"{name}: request_id + timestamps present",
          bool(data.get("request_id") and data.get("started_at") and data.get("finished_at")))
    result = data.get("result")
    check(f"{name}: result is a non-empty list", isinstance(result, list) and len(result) > 0,
          f"n={len(result) if isinstance(result, list) else result!r}")
    return result if isinstance(result, list) and result else None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--base-url", default="http://127.0.0.1:8061")
    ap.add_argument("--query", default="rekening dormant nasabah",
                    help="semantic query used for both searches")
    ap.add_argument("--k", type=int, default=5)
    ap.add_argument("--wait", type=float, default=0,
                    help="seconds to wait for /health before giving up (e.g. during pg_restore)")
    args = ap.parse_args()
    base, q, k = args.base_url.rstrip("/"), args.query, args.k

    print(f"== target {base}")
    if not wait_until_up(base, args.wait):
        check("service reachable", False, f"no 200 from {base}/health")
        return 1

    print("== health / readiness")
    st, body, hdr = call(base, "GET", "/health")
    check("GET /health 200 + status ok", st == 200 and body.get("status") == "ok", f"v={body.get('version')}")
    check("X-Request-ID header returned", "X-Request-ID" in hdr or "x-request-id" in hdr)
    st, body, _ = call(base, "GET", "/ready")
    check("GET /ready: postgres up", st == 200 and body.get("checks", {}).get("postgres") is True,
          f"status={body.get('status')} checks={body.get('checks')}")
    if body.get("status") == "degraded":
        print("  [WARN] degraded: embedding/bedrock down -> searches fall back to sparse-only")

    print("== POST /v1/search-tables")
    st, body, _ = call(base, "POST", "/v1/search-tables", {"query": q, "k": k})
    tables = envelope_ok("search-tables", st, body)
    first_table = None
    if tables:
        check("search-tables: len(result) <= k", len(tables) <= k, f"{len(tables)}/{k}")
        check("search-tables: item fields", all(TABLE_KEYS <= set(t) for t in tables),
              f"missing={sorted(TABLE_KEYS - set(tables[0]))}")
        scores = [t.get("score") for t in tables]
        check("search-tables: sorted by score desc",
              all(isinstance(s, (int, float)) for s in scores) and scores == sorted(scores, reverse=True))
        first_table = tables[0]["table_name"]
        print(f"  top table: {first_table} (score={tables[0].get('score'):.3f})")

    print("== POST /v1/search-columns")
    st, body, _ = call(base, "POST", "/v1/search-columns", {"query": q, "k": k})
    cols = envelope_ok("search-columns", st, body)
    if cols:
        check("search-columns: len(result) <= k", len(cols) <= k, f"{len(cols)}/{k}")
        check("search-columns: item fields", all(COLUMN_KEYS <= set(c) for c in cols),
              f"missing={sorted(COLUMN_KEYS - set(cols[0]))}")
        scores = [c.get("score") for c in cols]
        check("search-columns: sorted by score desc",
              all(isinstance(s, (int, float)) for s in scores) and scores == sorted(scores, reverse=True))

    if first_table:
        print(f"== POST /v1/search-columns (table_name={first_table})")
        st, body, _ = call(base, "POST", "/v1/search-columns",
                           {"query": q, "k": k, "table_name": first_table})
        scoped = envelope_ok("search-columns[table_name]", st, body)
        if scoped:
            check("search-columns[table_name]: all rows belong to that table",
                  all(c.get("table_name") == first_table for c in scoped))

    print("== validation (expect HTTP 422)")
    for label, path, payload in [
        ("search-tables query too short", "/v1/search-tables", {"query": "a"}),
        ("search-tables k out of range", "/v1/search-tables", {"query": q, "k": 999}),
        ("search-columns missing query", "/v1/search-columns", {"k": 3}),
        ("search-columns k out of range", "/v1/search-columns", {"query": q, "k": 0}),
    ]:
        st, _, _ = call(base, "POST", path, payload)
        check(label, st == 422, f"http={st}")

    failed = [n for n, ok, _ in _results if not ok]
    print(f"\n{len(_results) - len(failed)}/{len(_results)} checks passed")
    for n in failed:
        print(f"  FAILED: {n}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
