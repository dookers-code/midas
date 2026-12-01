#!/usr/bin/env python3
"""Parse Midas.lua SavedVariables and append new scans to a SQLite DB (stdlib only)."""
import glob, json, os, re, sqlite3, sys

WOW = os.environ.get("WOW_DIR", "/mnt/d/Blizzard Games/World of Warcraft/_forever_")
DB = os.environ.get("MIDAS_DB", os.path.join(os.path.dirname(__file__), "..", "midas.sqlite"))

TOKEN = re.compile(r'\s*(?:(--[^\n]*)|("(?:[^"\\]|\\.)*")|(-?\d+\.?\d*(?:[eE][-+]?\d+)?)|(true|false|nil)|([{}\[\],=])|([A-Za-z_]\w*))')

def parse_lua(text):
    """Minimal parser for the table-literal subset WoW writes to SavedVariables."""
    toks = []
    pos = 0
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            if text[pos:].strip() == "": break
            raise ValueError(f"parse error near {text[pos:pos+30]!r}")
        pos = m.end()
        if m.group(1): continue
        toks.append(m.groups()[1:])
    it = iter(toks); toks = list(toks); idx = 0

    def val():
        nonlocal idx
        s, n, k, p, ident = toks[idx]; idx += 1
        if s is not None:
            return bytes(s[1:-1], "utf8").decode("unicode_escape").encode("latin1", "ignore").decode("utf8", "ignore")
        if n is not None:
            f = float(n); return int(f) if f.is_integer() else f
        if k is not None: return {"true": True, "false": False, "nil": None}[k]
        if p == "{": return table()
        raise ValueError("unexpected token")

    def table():
        nonlocal idx
        d, arr = {}, 1
        while True:
            s, n, k, p, ident = toks[idx]
            if p == "}": idx += 1; break
            if p == ",": idx += 1; continue
            if p == "[":
                idx += 1; key = val(); idx += 2  # skip ']' and '='
                d[key] = val()
            elif ident is not None and toks[idx + 1][3] == "=":
                idx += 2; d[ident] = val()
            else:
                d[arr] = val(); arr += 1
        return d

    # top level: NAME = value
    out = {}
    while idx < len(toks):
        name = toks[idx][4]; idx += 2
        out[name] = val()
    return out

def saved_files():
    """Every account's Midas SavedVariables file."""
    return glob.glob(os.path.join(WOW, "WTF", "Account", "*", "SavedVariables", "Midas.lua"))

def load_saved(path):
    """The MidasDB table from one SavedVariables file (empty dict if the file has none)."""
    return parse_lua(open(path, encoding="utf8", errors="replace").read()).get("MidasDB") or {}

def open_db(path=DB):
    con = sqlite3.connect(path)
    con.executescript("""
    CREATE TABLE IF NOT EXISTS scans(id INTEGER PRIMARY KEY, time INTEGER, realm TEXT, rows INTEGER, ctx TEXT, UNIQUE(time, realm));
    CREATE TABLE IF NOT EXISTS prices(scan_id INTEGER, item_id INTEGER, min_buyout REAL, quantity INTEGER, num_auctions INTEGER,
                                      PRIMARY KEY(scan_id, item_id));
    CREATE INDEX IF NOT EXISTS prices_item ON prices(item_id);
    """)
    cols = [r[1] for r in con.execute("PRAGMA table_info(scans)")]
    if "ctx" not in cols: con.execute("ALTER TABLE scans ADD COLUMN ctx TEXT")
    if "mode" not in cols: con.execute("ALTER TABLE scans ADD COLUMN mode TEXT DEFAULT 'full'")
    return con

def archive(con, data):
    """Append the scans in one MidasDB table that are not in the database yet. Returns how many were added."""
    added = 0
    for scan in (data.get("scans") or {}).values():
        if con.execute("SELECT 1 FROM scans WHERE time=?", (scan["time"],)).fetchone(): continue
        realm = scan["realm"]
        if data.get("serverID") and "|" in realm:   # older scans carried a layer id as the server part
            realm = str(data["serverID"]) + "|" + realm.split("|", 1)[1]
        cur = con.execute("INSERT OR IGNORE INTO scans(time,realm,rows,ctx,mode) VALUES(?,?,?,?,?)",
                          (scan["time"], realm, scan["rows"], json.dumps(scan.get("ctx")), scan.get("mode", "full")))
        if cur.rowcount == 0: continue
        sid = cur.lastrowid
        con.executemany("INSERT INTO prices VALUES(?,?,?,?,?)",
                        [(sid, iid, v[1], v[2], v[3]) for iid, v in scan["items"].items()])
        added += 1
    con.commit()
    return added

def main():
    paths = saved_files()
    if not paths: sys.exit("Midas.lua not found; /reload in game first")
    con = open_db()
    added = sum(archive(con, load_saved(path)) for path in paths)
    print(f"added {added} new scan(s) to {os.path.abspath(DB)}")

if __name__ == "__main__":
    main()
