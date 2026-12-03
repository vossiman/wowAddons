"""Archive Auctionator's saved per-realm price cache without running SavedVariables as Lua."""
import hashlib
import json
import re
import sqlite3
import struct
import time
from pathlib import Path

# WoW's serializer emits one literal per line, including binary strings with
# embedded line breaks escaped. Only read the account-wide price database.
DATABASE = re.compile(rb"^AUCTIONATOR_PRICE_DATABASE\s*=\s*\{\s*$", re.M)
LUA_FIELD = re.compile(rb'^\[(?:"((?:\\.|[^"\\])*)"|(\d+))\]\s*=\s*')
ESCAPE = re.compile(rb'\\(\d{1,3}|.)')
# Some clients end each array entry with its index as a comment: `"chunk", -- [1]`.
ARRAY_COMMENT = re.compile(rb",?\s*--\s*\[\d+\]$")
ESCAPES = {b"n": b"\n", b"r": b"\r", b"t": b"\t", b"\\": b"\\", b'"': b'"', b"'": b"'"}


def unescape(value):
    def decode(match):
        c = match[1]
        if c.isdigit():
            return bytes([int(c)])
        if c not in ESCAPES:
            raise ValueError("unsupported Lua string escape")
        return ESCAPES[c]
    return ESCAPE.sub(decode, value)


def decode_part(raw):
    """Read definite-length CBOR values emitted by C_EncodingUtil.SerializeCBOR."""
    pos = 0

    def take(size):
        nonlocal pos
        if size > len(raw) - pos:
            raise ValueError("truncated CBOR")
        start, pos = pos, pos + size
        return raw[start:pos]

    def read(depth=0):
        if depth > 32:
            raise ValueError("excessively nested CBOR")
        major, arg = divmod(take(1)[0], 32)
        if arg < 24:
            n = arg
        elif arg <= 27:
            value = take(1 << (arg - 24))
            if major == 7 and arg in (25, 26, 27):
                return struct.unpack({25:">e", 26:">f", 27:">d"}[arg], value)[0]
            n = int.from_bytes(value, "big")
        else:
            raise ValueError("unsupported CBOR length")
        if major == 0:
            return n
        if major == 1:
            return -1 - n
        if major in (2, 3):
            return take(n)
        if major == 4:
            return [read(depth+1) for _ in range(n)]
        if major == 5:
            result = {}
            for _ in range(n):
                key = read(depth+1)
                if isinstance(key, (list, dict)):
                    raise ValueError("invalid CBOR table key")
                result[key] = read(depth+1)
            return result
        if major == 7 and arg in (20, 21, 22):
            return {20:False, 21:True, 22:None}[arg]
        raise ValueError("unsupported CBOR type")

    part = read()
    if part == []:
        part = {}  # WoW encodes an empty Lua table as a CBOR array.
    if pos != len(raw) or not isinstance(part, dict):
        raise ValueError("invalid Auctionator price chunk")
    return part


def saved_table(lines, depth=0):
    """Read WoW's line-oriented literal tables, preserving numeric chunk indices."""
    if depth > 32:
        raise ValueError("excessively nested SavedVariables")
    result, implicit = {}, 1
    for raw in lines:
        value = ARRAY_COMMENT.sub(b"", raw.strip(b" \t\r")).removesuffix(b",")
        if not value:
            continue
        if value == b"}":
            return result
        match = LUA_FIELD.match(value)
        if match:
            name, number = match.groups()
            key = unescape(name) if name is not None else int(number)
            value = value[match.end():]
        else:
            key, implicit = implicit, implicit + 1
        if value == b"{":
            result[key] = saved_table(lines, depth + 1)
        elif value == b"{}":
            result[key] = {}
        elif len(value) >= 2 and value.startswith(b'"') and value.endswith(b'"'):
            result[key] = unescape(value[1:-1])
        elif value in (b"true", b"false"):
            result[key] = value == b"true"
        else:
            try:
                result[key] = int(value)
            except ValueError:
                if not re.fullmatch(rb"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?", value):
                    raise ValueError("unsupported SavedVariables field") from None
                result[key] = float(value)
    raise ValueError("truncated saved price database")


def realm_prices(raw, depth=0):
    if depth > 32:
        raise ValueError("excessively nested Auctionator chunks")
    if isinstance(raw, bytes):
        raw = decode_part(raw)
    if not isinstance(raw, dict):
        raise ValueError("invalid Auctionator realm")
    prices = {}
    for key, entry in raw.items():
        if isinstance(key, int) and raw.get(b"serialized"):
            prices.update(realm_prices(entry, depth + 1))
            continue
        if key in (b"version", b"serialized", b"suffixes"):
            continue
        if isinstance(entry, bytes):
            entry = decode_part(entry)
        if not isinstance(entry, dict):
            raise ValueError("invalid Auctionator price entry")
        price = entry.get(b"m")
        if type(price) not in (int, float) or not (0 < price <= 2**53) or int(price) != price:
            continue
        days = entry.get(b"h")
        seen = max((int(d) for d in days if (isinstance(d, bytes) and d.isdigit()) or (type(d) is int and d >= 0)), default=None) if isinstance(days, dict) else None
        prices[key.decode("utf-8") if isinstance(key, bytes) else str(key)] = (int(price), seen)
    return prices


def price_tables(raw):
    start = DATABASE.search(raw)
    if start is None:
        raise ValueError("saved price database missing")
    table = saved_table(iter(raw[start.end():].split(b"\n")))
    if table.pop(b"__dbversion", None) != 8:
        raise ValueError("unsupported Auctionator database version")
    if any(not isinstance(name, bytes) for name in table):
        raise ValueError("invalid Auctionator realm name")
    return {name.decode("utf-8"): realm_prices(value) for name, value in table.items()}


def capture(directory, addons):
    paths = sorted((Path(addons).parent.parent / "WTF/Account").glob("*/SavedVariables/Auctionator.lua"))
    db = sqlite3.connect(directory / "ah.sqlite", timeout=30)
    try:
        db.executescript("""
            CREATE TABLE IF NOT EXISTS auctionator_file(path TEXT PRIMARY KEY, mtime_ns INTEGER, size INTEGER, inode INTEGER);
            CREATE TABLE IF NOT EXISTS auctionator_slice(id INTEGER PRIMARY KEY, account TEXT, realm TEXT,
                saved_ns INTEGER, observed_at INTEGER, digest TEXT, item_count INTEGER);
            CREATE INDEX IF NOT EXISTS auctionator_latest ON auctionator_slice(account,realm,id DESC);
            CREATE TABLE IF NOT EXISTS auctionator_price(slice_id INTEGER, item_key TEXT, copper INTEGER, seen_day INTEGER,
                PRIMARY KEY(slice_id,item_key)) WITHOUT ROWID;
        """)
        count = 0
        errors = []
        for path in paths:
            try:
                stat = path.stat()
                signature = stat.st_mtime_ns, stat.st_size, stat.st_ino
                lookup = "SELECT mtime_ns,size,inode FROM auctionator_file WHERE path=?"
                if db.execute(lookup, (str(path),)).fetchone() == signature:
                    continue
                realms = price_tables(path.read_bytes())
                digests = {name: hashlib.sha256(json.dumps(sorted(items.items()), separators=(",", ":")).encode()).hexdigest()
                           for name, items in realms.items()}
                account = path.parent.parent.name
                with db:
                    db.execute("BEGIN IMMEDIATE")
                    after = path.stat()
                    if signature != (after.st_mtime_ns, after.st_size, after.st_ino):
                        raise ValueError("Auctionator save changed during read; retry on next check")
                    if db.execute(lookup, (str(path),)).fetchone() == signature:
                        continue
                    for realm, items in realms.items():
                        digest = digests[realm]
                        last = db.execute("SELECT digest FROM auctionator_slice WHERE account=? AND realm=? ORDER BY id DESC LIMIT 1",
                                          (account,realm)).fetchone()
                        if last == (digest,):
                            continue
                        cur = db.execute("INSERT INTO auctionator_slice(account,realm,saved_ns,observed_at,digest,item_count) VALUES (?,?,?,?,?,?)",
                                         (account, realm, stat.st_mtime_ns, int(time.time()), digest, len(items)))
                        db.executemany("INSERT INTO auctionator_price VALUES (?,?,?,?)",
                                       ((cur.lastrowid, key, price, day) for key,(price,day) in items.items()))
                        count += 1
                    db.execute("INSERT OR REPLACE INTO auctionator_file VALUES (?,?,?,?)", (str(path), *signature))
            except (OSError, ValueError) as exc:
                errors.append(f"{path}: {exc}")
        if errors:
            raise ValueError("; ".join(errors))
        return count
    finally:
        db.close()
