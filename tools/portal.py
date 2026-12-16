#!/usr/bin/env python3
"""Midas portal: a local web page for browsing Midas's data (standard library only).

    tools/portal.py                 # serve http://127.0.0.1:8787
    tools/portal.py --port 9000     # another port
    tools/portal.py --no-ingest     # don't archive new scans into midas.sqlite

Reads SavedVariables/Midas.lua (re-read automatically whenever the game writes it) and midas.sqlite (scan
history). New scans in the SavedVariables are archived to SQLite on load, exactly as tools/ingest.py does.
Binds to 127.0.0.1 only. From WSL, open the address in a Windows browser.
"""
import argparse, json, os, re, sqlite3, sys, threading, time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ingest

PAGE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "portal.html")
SAMPLE_GAP = 6 * 3600

# ---------------------------------------------------------------- price logic (mirrors Midas/Prices.lua)

def seq(t):
    """A Lua array (parsed as {1: a, 2: b}) as a Python list, holes as None."""
    if isinstance(t, list): return t
    if not isinstance(t, dict) or not t: return []
    n = max(k for k in t if isinstance(k, int)) if any(isinstance(k, int) for k in t) else 0
    return [t.get(i) for i in range(1, n + 1)]

def median(v):
    c = sorted(v); n = len(c)
    if n == 0: return None
    return c[n // 2] if n % 2 else (c[n // 2 - 1] + c[n // 2]) / 2

MV_WINDOW = 7 * 86400   # market value looks at the week before the newest sample (ns.MV_WINDOW)
MV_MIN_RECENT = 3

def recent_samples(h, ht):
    """The samples market value is taken from (ns.RecentSamples): those within a week of the newest sample's time;
    the newest 3 when fewer than 3 are. A sample without a time counts as old; no times at all: every sample."""
    times = [ht[i] if ht and i < len(ht) else None for i in range(len(h))]
    timed = [t for t in times if t is not None]
    if not timed: return h
    newest = max(timed)
    keep = [x for x, t in zip(h, times) if t is not None and t >= newest - MV_WINDOW]
    return keep if len(keep) >= MV_MIN_RECENT else h[-MV_MIN_RECENT:]

def market_value(h, ht=None):
    """Average of the samples within a factor of two of their median (ns.MarketValue). With `ht` (the samples'
    times), only the recent ones: see recent_samples."""
    if ht: h = recent_samples(h, ht)
    h = [x for x in h if x is not None]
    if not h: return None
    if len(h) < 3: return sum(h) / len(h)
    med = median(h)
    keep = [x for x in h if med / 2 <= x <= med * 2]
    return sum(keep) / len(keep) if keep else med

def ah_label(key):
    """'6933|1|Alliance' -> 'Alliance'; also copes with legacy keys like 'Stormwind City|Alliance' or '-Alliance'."""
    return re.split(r"[|-]", key or "")[-1] or key

def trend(points, cur, now, days=7):
    """Percent change of `cur` against the oldest point inside the window (points: [(time, price)], oldest first).
    None unless that point is at least 6 hours older than the newest one (same rule as ns.Trend)."""
    if cur is None or len(points) < 2: return None
    inside = [p for p in points if now - p[0] <= days * 86400 and p[1]]
    if len(inside) < 2: return None
    first, last = inside[0], points[-1]
    if last[0] - first[0] < SAMPLE_GAP: return None
    return (cur / first[1] - 1) * 100

# ---------------------------------------------------------------- query language (mirrors Midas/Search.lua)

def parse_money(s):
    m = re.fullmatch(r"(\d*\.?\d+)([gsc]?)", s)
    if not m: return None
    return float(m.group(1)) * {"s": 100, "c": 1}.get(m.group(2), 10000)

def parse_age(s):
    m = re.fullmatch(r"(\d*\.?\d+)([mhd]?)", s)
    if not m: return None
    return float(m.group(1)) * {"m": 60, "d": 86400}.get(m.group(2), 3600)

def parse_num(s):
    try: return float(s)
    except ValueError: return None

FIELDS = {
    "mv": (lambda r, now: r["mv"], parse_money),
    "min": (lambda r, now: r["m"], parse_money),
    "lowest": (lambda r, now: r["m"], parse_money),
    "qty": (lambda r, now: r["q"], parse_num),
    "age": (lambda r, now: now - r["t"], parse_age),
    "id": (lambda r, now: r["id"], parse_num),
    "trend": (lambda r, now: r["trend"], parse_num),   # portal extra: 7-day change in percent
}
OPS = {">": lambda a, b: a > b, "<": lambda a, b: a < b, ">=": lambda a, b: a >= b,
       "<=": lambda a, b: a <= b, "=": lambda a, b: a == b, "==": lambda a, b: a == b}

def parse_query(text):
    q = {"terms": [], "filters": [], "group": None, "unsupported": []}
    for word in (text or "").split():
        w = word.lower()
        m = re.fullmatch(r"([a-z]+)([<>=]+)(.+)", w)
        if m and m.group(1) in FIELDS and m.group(2) in OPS:
            get, parse = FIELDS[m.group(1)]
            v = parse(m.group(3))
            if v is not None:
                q["filters"].append((get, OPS[m.group(2)], v)); continue
        m = re.fullmatch(r"(g|group):(.+)", w)
        if m: q["group"] = m.group(2).replace("_", " "); continue
        if re.fullmatch(r"(t|type|c|class|s|sub):.+", w):
            q["unsupported"].append(word); continue   # categories come from the game client, not saved data
        q["terms"].append(w)
    return q

def match(row, q, now, group_set=None):
    for get, op, v in q["filters"]:
        x = get(row, now)
        if x is None or not op(x, v): return False
    if group_set is not None and row["id"] not in group_set: return False
    name = (row["name"] or "").lower()
    for term in q["terms"]:
        if term not in name and not (term.isdigit() and int(term) == row["id"]): return False
    return True

def plain(text):
    """Strip WoW UI escape codes from a log line: coin textures become g/s/c, colours and other textures vanish."""
    def tex(m):
        coin = re.search(r"UI-(Gold|Silver|Copper)Icon", m.group(1))
        return coin.group(1)[0].lower() if coin else ""
    text = re.sub(r"\|T([^|]*)\|t", tex, str(text))
    text = re.sub(r"\|c[0-9a-fA-F]{8}|\|r", "", text)
    return re.sub(r"(\d) ([gsc])\b", r"\1\2", text)

# ---------------------------------------------------------------- data

class Data:
    """Everything loaded from the SavedVariables and SQLite; replaced wholesale on reload."""

    def __init__(self, db_path, do_ingest):
        self.db_path, self.do_ingest = db_path, do_ingest
        self.lock = threading.Lock()
        self.stamp = None
        self.load()

    def files(self):
        return sorted(ingest.saved_files())

    def current_stamp(self):
        out = []
        for p in self.files():
            try: out.append((p, os.stat(p).st_mtime))
            except OSError: pass
        return tuple(out)

    def maybe_reload(self):
        if self.current_stamp() != self.stamp:
            with self.lock:
                if self.current_stamp() != self.stamp: self.load()

    def load(self):
        t0 = time.time()
        stamp = self.current_stamp()
        sv = {"names": {}, "prices": {}, "listings": {}, "groups": [], "scans": [], "lastScan": {},
              "log": [], "postLog": [], "shopLog": [], "settings": {}, "activeAH": None}
        warnings, added = [], 0
        con = ingest.open_db(self.db_path) if self.do_ingest else (sqlite3.connect(self.db_path) if os.path.exists(self.db_path) else None)
        for path, _ in stamp:
            try: d = ingest.load_saved(path)
            except Exception as e:
                warnings.append(f"could not read {path}: {e}"); continue
            if self.do_ingest and con is not None: added += ingest.archive(con, d)
            sv["names"].update({int(k): v for k, v in (d.get("names") or {}).items()})
            for key, db in (d.get("prices") or {}).items():
                dst = sv["prices"].setdefault(key, {})
                for iid, rec in db.items():
                    if iid not in dst or (rec.get("t") or 0) > (dst[iid].get("t") or 0): dst[iid] = rec
            for key, db in (d.get("listings") or {}).items(): sv["listings"].setdefault(key, {}).update(db)
            sv["groups"] += seq(d.get("groups"))
            sv["scans"] += [s for s in seq(d.get("scans")) if s]
            sv["lastScan"].update(d.get("lastScan") or {})
            for k in ("log", "postLog", "shopLog"): sv[k] += [x for x in seq(d.get(k)) if x]
            sv["settings"] = d.get("settings") or sv["settings"]
            sv["activeAH"] = d.get("activeAH") or sv["activeAH"]
        if not stamp: warnings.append("Midas.lua not found: /reload in game, or set WOW_DIR")
        self.sv, self.warnings, self.added = sv, warnings, added
        self.history = self.load_history(con)
        if con is not None: con.close()
        self.build_rows()
        self.stamp, self.loaded_at, self.load_seconds = stamp, time.time(), time.time() - t0
        print(f"loaded {sum(len(v) for v in sv['prices'].values())} prices, {len(self.scans)} scans"
              f"{f', archived {added} new' if added else ''} in {self.load_seconds:.1f}s", flush=True)

    def load_history(self, con):
        """Scans from SQLite plus any in the SavedVariables not archived yet: {label: [scan]} and per-item points."""
        scans = {}
        if con is not None:
            try:
                for sid, t, realm, rows, mode in con.execute("SELECT id, time, realm, rows, mode FROM scans"):
                    scans[t] = {"id": sid, "time": t, "key": realm, "label": ah_label(realm), "rows": rows,
                                "mode": mode or "full", "archived": True, "items": None}
            except sqlite3.Error as e: self.warnings.append(f"sqlite: {e}")
        for s in self.sv["scans"]:
            t = s.get("time")
            if t and t not in scans:
                scans[t] = {"id": None, "time": t, "key": s.get("realm"), "label": ah_label(s.get("realm")),
                            "rows": s.get("rows"), "mode": s.get("mode", "full"), "archived": False,
                            "items": {int(k): seq(v) for k, v in (s.get("items") or {}).items()}}
        self.scans = sorted(scans.values(), key=lambda s: s["time"])
        for s in self.scans: s["n_items"] = len(s["items"]) if s["items"] is not None else None
        # per-item points: {(label, item): [(time, min, qty, n, mode)]}
        points = {}
        if con is not None:
            try:
                for t, realm, mode, iid, mn, q, n in con.execute(
                        "SELECT s.time, s.realm, s.mode, p.item_id, p.min_buyout, p.quantity, p.num_auctions "
                        "FROM prices p JOIN scans s ON s.id = p.scan_id ORDER BY s.time"):
                    points.setdefault((ah_label(realm), iid), []).append((t, mn, q, n, mode or "full"))
                counts = dict(con.execute("SELECT scan_id, COUNT(*) FROM prices GROUP BY scan_id"))
                for s in self.scans:
                    if s["archived"]: s["n_items"] = counts.get(s["id"], 0)
            except sqlite3.Error as e: self.warnings.append(f"sqlite: {e}")
        for s in self.scans:
            if s["items"] is None: continue
            for iid, v in s["items"].items():
                points.setdefault((s["label"], iid), []).append((s["time"], v[0], v[1] if len(v) > 1 else None,
                                                                 v[2] if len(v) > 2 else None, s["mode"]))
            s["items"] = None
        for v in points.values(): v.sort()
        return points

    def item_points(self, key, iid):
        """Price points for one item on one AH: scan history plus the price DB's own timestamped samples."""
        label = ah_label(key)
        pts = {p[0]: p[1] for p in self.history.get((label, iid), []) if p[1]}
        rec = self.sv["prices"].get(key, {}).get(iid)
        if rec:
            h, ht = seq(rec.get("h")), seq(rec.get("ht"))
            if h and not ht and rec.get("st"): ht = [None] * (len(h) - 1) + [rec["st"]]
            for p, t in zip(h, ht):
                if p and t and t not in pts: pts[t] = p
            if rec.get("m") and rec.get("t") and rec["t"] not in pts: pts[rec["t"]] = rec["m"]
        return sorted(pts.items())

    def build_rows(self):
        now = time.time()
        names = self.sv["names"]
        self.rows = {}
        for key, db in self.sv["prices"].items():
            rows = []
            for iid, rec in db.items():
                pts = self.item_points(key, iid)
                rows.append({"id": iid, "name": names.get(iid), "m": rec.get("m") or 0,
                             "mv": market_value(seq(rec.get("h")), seq(rec.get("ht"))) or 0, "q": rec.get("q") or 0,
                             "t": rec.get("t") or 0, "trend": trend(pts, rec.get("m"), now)})
            self.rows[key] = rows

    # ------------------------------------------------------------ views

    def ah_keys(self):
        keys = list(self.sv["prices"])
        active = self.sv["activeAH"]
        keys.sort(key=lambda k: (k != active, ah_label(k)))
        return keys

    def group_items(self, group, key, now, warn):
        ids = set()
        for e in seq(group.get("entries")):
            if not e: continue
            if e.get("type") == "item" and e.get("id"): ids.add(int(e["id"]))
            elif e.get("type") == "query":
                q = parse_query(e.get("text"))
                if q["unsupported"]:
                    warn.append(f"group {group.get('name')}: saved search \"{e.get('text')}\" uses categories, "
                                "which only the game knows; its items are left out here")
                    continue
                ids |= {r["id"] for r in self.rows.get(key, []) if match(r, q, now)}
        return ids

    def find_group(self, name):
        for g in self.sv["groups"]:
            if g and (g.get("name") or "").lower() == name.lower(): return g
        return None

    def state(self):
        last = self.scans[-1]["time"] if self.scans else None
        return {
            "ahs": [{"key": k, "label": ah_label(k), "items": len(self.rows.get(k, [])),
                     "lastScan": self.sv["lastScan"].get(k)} for k in self.ah_keys()],
            "activeAH": self.sv["activeAH"], "loadedAt": self.loaded_at, "loadSeconds": round(self.load_seconds, 2),
            "files": [{"path": p, "mtime": m} for p, m in self.stamp], "names": len(self.sv["names"]),
            "scans": len(self.scans), "archived": sum(1 for s in self.scans if s["archived"]),
            "lastScanTime": last, "addedOnLoad": self.added, "ingest": self.do_ingest,
            "groups": [g.get("name") for g in self.sv["groups"] if g],
            "warnings": self.warnings, "now": time.time(),
        }

    def search(self, text, key, sort, desc, limit):
        now = time.time()
        key = key if key in self.rows else (self.ah_keys() or [None])[0]
        q = parse_query(text)
        warn = []
        if q["unsupported"]:
            warn.append("category filters (" + " ".join(q["unsupported"]) + ") need the game client and are ignored here")
        gset = None
        if q["group"]:
            g = self.find_group(q["group"])
            if g: gset = self.group_items(g, key, now, warn)
            else: warn.append(f"no group named \"{q['group']}\""); gset = set()
        rows = [r for r in self.rows.get(key, []) if match(r, q, now, gset)]
        if sort not in ("name", "m", "mv", "q", "t", "trend", "id"): sort = "name"
        if sort == "name": rows.sort(key=lambda r: ((r["name"] or "~").lower(), r["id"]), reverse=desc)
        else:
            missing = [r for r in rows if r[sort] is None]
            rows = sorted((r for r in rows if r[sort] is not None), key=lambda r: r[sort], reverse=desc) + missing
        return {"ah": key, "total": len(rows), "rows": rows[:limit], "warnings": warn, "now": now}

    def item(self, iid):
        now = time.time()
        out = {"id": iid, "name": self.sv["names"].get(iid), "ahs": [], "listings": [], "groups": []}
        for key in self.ah_keys():
            rec = self.sv["prices"][key].get(iid)
            hist = self.history.get((ah_label(key), iid), [])
            if not rec and not hist: continue
            pts = self.item_points(key, iid)
            out["ahs"].append({
                "key": key, "label": ah_label(key),
                "m": rec and rec.get("m"), "mv": rec and market_value(seq(rec.get("h")), seq(rec.get("ht"))), "q": rec and rec.get("q"),
                "t": rec and rec.get("t"), "trend": trend(pts, rec and rec.get("m"), now),
                "points": [{"t": t, "p": p} for t, p in pts],
                "scans": [{"t": t, "p": p, "q": q, "n": n, "mode": mode} for t, p, q, n, mode in hist],
            })
            lst = self.sv["listings"].get(key, {}).get(iid)
            if lst:   # seller names are left out on purpose, as in the tooltip
                out["listings"].append({"key": key, "label": ah_label(key), "t": lst.get("t"), "kind": lst.get("k"),
                                        "rows": [{"p": x.get("p"), "q": x.get("q")} for x in seq(lst.get("l")) if x]})
        for g in self.sv["groups"]:
            if not g: continue
            for key in self.ah_keys()[:1] or [None]:
                if iid in self.group_items(g, key, now, []): out["groups"].append(g.get("name"))
        return out

    def groups(self, key):
        now = time.time()
        key = key if key in self.rows else (self.ah_keys() or [None])[0]
        by_id = {r["id"]: r for r in self.rows.get(key, [])}
        out = []
        for g in self.sv["groups"]:
            if not g: continue
            warn = []
            ids = self.group_items(g, key, now, warn)
            entries = [e for e in seq(g.get("entries")) if e]
            items = [by_id.get(i) or {"id": i, "name": self.sv["names"].get(i), "m": None, "mv": None, "q": None,
                                      "t": None, "trend": None} for i in ids]
            items.sort(key=lambda r: (r["name"] or "~").lower())
            out.append({"name": g.get("name"), "created": g.get("created"), "warnings": warn,
                        "queries": [e.get("text") for e in entries if e.get("type") == "query"],
                        "items": items})
        return {"ah": key, "groups": out}

    def scan_list(self):
        return [{k: s[k] for k in ("time", "key", "label", "rows", "mode", "archived", "n_items")} for s in reversed(self.scans)]

    def logs(self):
        return {k: [plain(x) for x in self.sv[k]] for k in ("log", "postLog", "shopLog")}

# ---------------------------------------------------------------- HTTP

class Handler(BaseHTTPRequestHandler):
    data = None

    def log_message(self, fmt, *args): pass

    def send(self, code, body, ctype):
        b = body.encode("utf8") if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b)

    def json(self, obj, code=200): self.send(code, json.dumps(obj, separators=(",", ":")), "application/json")

    def do_GET(self):
        # only answer requests addressed to this machine (blocks DNS-rebinding pages from reading the data)
        host = (self.headers.get("Host") or "").rsplit(":", 1)[0]
        if host not in ("127.0.0.1", "localhost", "[::1]"):
            return self.send(403, "forbidden", "text/plain")
        u = urlparse(self.path)
        a = {k: v[-1] for k, v in parse_qs(u.query).items()}
        d = self.data
        try:
            if u.path in ("/", "/index.html"):
                with open(PAGE, encoding="utf8") as f: return self.send(200, f.read(), "text/html; charset=utf-8")
            d.maybe_reload()
            if u.path == "/api/state": return self.json(d.state())
            if u.path == "/api/search":
                return self.json(d.search(a.get("q", ""), a.get("ah"), a.get("sort", "name"), a.get("desc") == "1",
                                          min(int(a.get("limit", 200)), 5000)))
            if u.path == "/api/item": return self.json(d.item(int(a.get("id", 0))))
            if u.path == "/api/groups": return self.json(d.groups(a.get("ah")))
            if u.path == "/api/scans": return self.json(d.scan_list())
            if u.path == "/api/logs": return self.json(d.logs())
            if u.path == "/api/reload":
                with d.lock: d.load()
                return self.json(d.state())
            return self.send(404, "not found", "text/plain")
        except (ValueError, KeyError) as e:
            return self.json({"error": str(e)}, 400)

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=int(os.environ.get("MIDAS_PORT", 8787)))
    ap.add_argument("--db", default=ingest.DB)
    ap.add_argument("--no-ingest", action="store_true", help="read midas.sqlite but don't add new scans to it")
    args = ap.parse_args()
    Handler.data = Data(args.db, not args.no_ingest)
    srv = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"Midas portal on http://127.0.0.1:{args.port}  (Ctrl+C to stop)", flush=True)
    try: srv.serve_forever()
    except KeyboardInterrupt: pass

if __name__ == "__main__":
    main()
