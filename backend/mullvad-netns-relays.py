#!/usr/bin/env python3
"""Relay-list helper for mullvad-netns.  Stdlib only; run as `python3 -I`.

Runs as root under mullvad-netns.  It never reads or writes the WireGuard
private key; the shell script prepends the [Interface] section itself.

Usage (all subcommands print errors on one stderr line):

  merge --v2 FILE --www FILE --out-dir DIR [--now EPOCH] [--min-relays N]
      Validate and merge the v2 feed and the www feed by hostname and write
      DIR/relays.json and DIR/relays.tsv as a pair (mode 644): both are written to
      temp files in DIR first, then renamed, json first and tsv last.  Relays that
      fail validation are skipped; the run fails (exit 1, nothing written) on
      structural errors, if more than 5% of relays are invalid, or if fewer
      than N (default 50) relays remain.
      relays.tsv: first line "#v1<TAB>fetched=<epoch>", then per relay the
      tab-separated columns hostname country_code country_name city_code
      city_name active owned provider ipv4_in daita multihop weight, sorted by
      country name, city name, hostname.
  exists --relays FILE HOST
      Exit 0 if HOST is in the list (active or not), else 3.
  peer --relays FILE HOST [--exit EXIT]
      Print the wg setconf [Peer] section.  HOST must be active.  With --exit
      (multihop) HOST is the entry relay, EXIT must be active, have a
      multihop_port and differ from HOST.
  pick --relays FILE LOCATION [--exclude H,H] [--seed N] [--multihop]
      LOCATION is "cc" or "cc-city".  Weighted random active relay hostname
      (with --multihop only relays that have a multihop port); exit 3 if none.
  substitute --relays FILE HOST [--exclude H,H] [--multihop] [--seed N]
      Boot-time replacement for a saved relay.  Prints "HOST self" when HOST is
      active (and multihop-capable with --multihop), else "NEW city" (weighted
      pick in HOST's city), else "NEW country" (same country, from the hostname
      prefix; HOST need not be in the list).  Never leaves the country.  Exit 3
      if nothing qualifies.
  failover-pick --relays FILE --current H --scope city|country [--exclude H,H]
      Next active relay in the current city (hostname order after the current
      one, wrapping), then, for scope=country, in the same country.  Exit 3
      if none.
  cycle --relays FILE --current H next|prev
      Next/previous active relay in the current relay's city; exit 3 if there
      is no other one.
  probe-parse
      Read the am.i.mullvad.net JSON on stdin; print
      "<mullvad_exit_ip 1|0>|<ip>|<country>|<city>" with values sanitised.

Exit codes: 0 ok, 1 error, 2 usage, 3 no match.
"""
import argparse
import ipaddress
import json
import os
import random
import re
import sys
import tempfile
import time

HOST_RE = re.compile(r"^[a-z]{2}-[a-z0-9]+-wg-[0-9a-z-]+$")
CC_RE = re.compile(r"^[a-z]{2}$")
CITY_RE = re.compile(r"^[a-z0-9]{2,8}$")
KEY_RE = re.compile(r"^[A-Za-z0-9+/]{43}=$")
LOC_RE = re.compile(r"^[a-z]{2}(-[a-z0-9]{2,8})?$")
CTRL_RE = re.compile(r"[\x00-\x1f\x7f]")
MAX_RELAYS = 5000


class Fail(Exception):
    def __init__(self, msg, code=1):
        super().__init__(msg)
        self.code = code


def clean(value, limit=80):
    """Strip control characters (tabs, newlines included) and bound length."""
    if not isinstance(value, str):
        raise ValueError("not a string")
    return CTRL_RE.sub(" ", value).strip()[:limit]


def as_ipv4(value):
    if not isinstance(value, str):
        raise ValueError("ip")
    addr = ipaddress.IPv4Address(value)
    if not addr.is_global or addr.is_multicast:
        raise ValueError("ip not global unicast")
    return str(addr)


def as_port(value):
    if isinstance(value, bool) or not isinstance(value, int) or not 1 <= value <= 65535:
        raise ValueError("port")
    return value


def load_json(path):
    try:
        with open(path, "rb") as fh:
            data = fh.read(8 * 1024 * 1024 + 1)
        if len(data) > 8 * 1024 * 1024:
            raise Fail("%s: too large" % path)
        return json.loads(data)
    except (OSError, ValueError) as exc:
        raise Fail("%s: %s" % (path, exc))


def validate_v2(doc):
    if not isinstance(doc, dict) or not isinstance(doc.get("locations"), dict):
        raise Fail("v2 feed: missing locations")
    wg = doc.get("wireguard")
    if not isinstance(wg, dict) or not isinstance(wg.get("relays"), list):
        raise Fail("v2 feed: missing wireguard.relays")
    if len(wg["relays"]) > MAX_RELAYS:
        raise Fail("v2 feed: too many relays")
    return doc["locations"], wg["relays"]


def merge(v2, www, now, min_relays):
    locations, v2_relays = validate_v2(v2)
    if not isinstance(www, list) or len(www) > MAX_RELAYS:
        raise Fail("www feed: expected a list")
    www_by_host = {}
    for item in www:
        if isinstance(item, dict) and isinstance(item.get("hostname"), str):
            www_by_host[item["hostname"]] = item
    merged, seen, invalid = [], set(), 0
    for r in v2_relays:
        try:
            if not isinstance(r, dict):
                raise ValueError("relay")
            host = r["hostname"]
            if not isinstance(host, str) or len(host) > 64 or not HOST_RE.match(host):
                raise ValueError("hostname")
            if host in seen:
                raise ValueError("duplicate")
            cc, city, rest = host.split("-", 2)
            if not CC_RE.match(cc) or not CITY_RE.match(city):
                raise ValueError("location")
            loc = r.get("location")
            if loc != "%s-%s" % (cc, city):
                raise ValueError("location mismatch")
            w = www_by_host.get(host, {})
            info = locations.get(loc)
            if not isinstance(info, dict):
                info = {}
            cname = clean(w.get("country_name") or info.get("country") or "")
            tname = clean(w.get("city_name") or info.get("city") or "")
            if not cname or not tname:
                raise ValueError("names")
            key = r["public_key"]
            if not isinstance(key, str) or not KEY_RE.match(key):
                raise ValueError("key")
            for flag in ("active", "owned"):
                if not isinstance(r[flag], bool):
                    raise ValueError(flag)
            weight = r.get("weight", 100)
            if isinstance(weight, bool) or not isinstance(weight, int) or not 0 <= weight <= 100000:
                raise ValueError("weight")
            mport = w.get("multihop_port", 0)
            mport = as_port(mport) if mport else 0
            ip6 = r.get("ipv6_addr_in") or ""
            if ip6:
                ip6 = str(ipaddress.IPv6Address(ip6))
            merged.append({
                "hostname": host, "country_code": cc, "country_name": cname,
                "city_code": city, "city_name": tname,
                "active": r["active"], "owned": r["owned"],
                "provider": clean(r.get("provider") or "", 64),
                "ipv4_addr_in": as_ipv4(r["ipv4_addr_in"]), "ipv6_addr_in": ip6,
                "public_key": key, "multihop_port": mport,
                "daita": w.get("daita") is True, "weight": weight,
            })
            seen.add(host)
        except (KeyError, ValueError, TypeError, ipaddress.AddressValueError):
            invalid += 1
    total = len(v2_relays)
    if invalid * 20 > total:
        raise Fail("too many invalid relays (%d of %d)" % (invalid, total))
    if len(merged) < min_relays:
        raise Fail("only %d valid relays, need %d; keeping old list" % (len(merged), min_relays))
    merged.sort(key=lambda r: (r["country_name"], r["city_name"], r["hostname"]))
    return {"version": 1, "fetched": now, "relays": merged}


def write_temp(path, text):
    """Write TEXT to a fsynced 644 temp file next to PATH; return its name."""
    d = os.path.dirname(path) or "."
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".relays.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o644)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return tmp


def write_pair(items):
    """Replace several files as a set: every temp is complete before the first
    rename, and the renames run in the given order (put the file readers key
    off last)."""
    temps = []
    try:
        for path, text in items:
            temps.append((write_temp(path, text), path))
        while temps:
            tmp, path = temps[0]
            os.replace(tmp, path)
            temps.pop(0)
    finally:
        for tmp, _ in temps:
            try:
                os.unlink(tmp)
            except OSError:
                pass


def to_tsv(doc):
    lines = ["#v1\tfetched=%d" % doc["fetched"]]
    for r in doc["relays"]:
        lines.append("\t".join([
            r["hostname"], r["country_code"], r["country_name"], r["city_code"],
            r["city_name"], "1" if r["active"] else "0", "1" if r["owned"] else "0",
            r["provider"], r["ipv4_addr_in"], "1" if r["daita"] else "0",
            "1" if r["multihop_port"] else "0", str(r["weight"]),
        ]))
    return "\n".join(lines) + "\n"


def load_relays(path):
    doc = load_json(path)
    if not isinstance(doc, dict) or not isinstance(doc.get("relays"), list):
        raise Fail("%s: not a merged relay list" % path)
    return doc["relays"]


def find(relays, host):
    for r in relays:
        if r["hostname"] == host:
            return r
    return None


def need_active(relays, host, what="relay"):
    if not isinstance(host, str) or not HOST_RE.match(host):
        raise Fail("invalid %s hostname" % what)
    r = find(relays, host)
    if r is None:
        raise Fail("unknown %s: %s" % (what, host))
    if not r["active"]:
        raise Fail("%s %s is not active" % (what, host))
    return r


def weighted(cands, rng):
    cands = sorted(cands, key=lambda r: r["hostname"])
    weights = [r["weight"] for r in cands]
    if sum(weights) <= 0:
        weights = [1] * len(cands)
    return rng.choices(cands, weights=weights, k=1)[0]


def excluded(arg):
    return set(x for x in (arg or "").split(",") if x)


def city_of(r):
    return (r["country_code"], r["city_code"])


def ordered_after(cands, current):
    """First candidate after `current` in hostname order, wrapping."""
    cands = sorted(cands, key=lambda r: r["hostname"])
    after = [r for r in cands if r["hostname"] > current]
    return (after or cands)[0]


def cmd_merge(a):
    v2, www = load_json(a.v2), load_json(a.www)
    now = int(a.now) if a.now is not None else int(time.time())
    doc = merge(v2, www, now, a.min_relays)
    os.makedirs(a.out_dir, exist_ok=True)
    write_pair([
        (os.path.join(a.out_dir, "relays.json"), json.dumps(doc, sort_keys=True, indent=0) + "\n"),
        (os.path.join(a.out_dir, "relays.tsv"), to_tsv(doc)),
    ])
    print("%d relays" % len(doc["relays"]))


def cmd_exists(a):
    if not HOST_RE.match(a.host) or find(load_relays(a.relays), a.host) is None:
        raise Fail("unknown relay", 3)


def cmd_peer(a):
    relays = load_relays(a.relays)
    entry = need_active(relays, a.host, "relay")
    if a.exit:
        ex = need_active(relays, a.exit, "exit relay")
        if ex["hostname"] == entry["hostname"]:
            raise Fail("entry and exit must differ")
        if not ex["multihop_port"]:
            raise Fail("exit relay %s does not support multihop" % a.exit)
        key, port = ex["public_key"], ex["multihop_port"]
    else:
        key, port = entry["public_key"], 51820
    print("[Peer]\nPublicKey = %s\nEndpoint = %s:%d\nAllowedIPs = 0.0.0.0/0, ::/0\n"
          "PersistentKeepalive = 25" % (key, entry["ipv4_addr_in"], port))


def cmd_pick(a):
    if not LOC_RE.match(a.location):
        raise Fail("invalid location", 2)
    cc, _, city = a.location.partition("-")
    ex = excluded(a.exclude)
    cands = [r for r in load_relays(a.relays) if r["active"] and r["hostname"] not in ex
             and r["country_code"] == cc and (not city or r["city_code"] == city)
             and (not a.multihop or r["multihop_port"])]
    if not cands:
        raise Fail("no active relay in %s" % a.location, 3)
    print(weighted(cands, random.Random(a.seed))["hostname"])


def cmd_substitute(a):
    if not HOST_RE.match(a.host):
        raise Fail("invalid hostname", 2)
    relays = load_relays(a.relays)
    ex = excluded(a.exclude)
    rng = random.Random(a.seed)

    def ok(r):
        return r["active"] and r["hostname"] not in ex and (not a.multihop or r["multihop_port"])
    me = find(relays, a.host)
    if me is not None and ok(me):
        print("%s self" % a.host)
        return
    cc, city = a.host.split("-", 2)[:2]
    others = [r for r in relays if ok(r) and r["hostname"] != a.host and r["country_code"] == cc]
    for scope, cands in (("city", [r for r in others if r["city_code"] == city]),
                         ("country", others)):
        if cands:
            print("%s %s" % (weighted(cands, rng)["hostname"], scope))
            return
    raise Fail("no usable relay for %s in its city or country" % a.host, 3)


def cmd_failover_pick(a):
    relays = load_relays(a.relays)
    cur = find(relays, a.current)
    if cur is None:
        raise Fail("current relay not in list", 3)
    ex = excluded(a.exclude) | {a.current}
    ok = [r for r in relays if r["active"] and r["hostname"] not in ex]
    same_city = [r for r in ok if city_of(r) == city_of(cur)]
    if same_city:
        print(ordered_after(same_city, a.current)["hostname"])
        return
    if a.scope == "country":
        same_cc = [r for r in ok if r["country_code"] == cur["country_code"]]
        if same_cc:
            print(ordered_after(same_cc, a.current)["hostname"])
            return
    raise Fail("no failover candidate", 3)


def cmd_cycle(a):
    relays = load_relays(a.relays)
    cur = find(relays, a.current)
    if cur is None:
        raise Fail("current relay not in list", 3)
    cands = sorted((r for r in relays if r["active"] and city_of(r) == city_of(cur)),
                   key=lambda r: r["hostname"])
    names = [r["hostname"] for r in cands if r["hostname"] != a.current]
    if not names:
        raise Fail("no other active relay in this city", 3)
    before = [n for n in names if n < a.current]
    after = [n for n in names if n > a.current]
    if a.direction == "next":
        print((after or before)[0])
    else:
        print((before or after)[-1])


def cmd_probe_parse(a):
    try:
        doc = json.loads(sys.stdin.read(65536))
    except ValueError:
        raise Fail("bad probe json")
    if not isinstance(doc, dict):
        raise Fail("bad probe json")
    ok = doc.get("mullvad_exit_ip") is True

    def field(name):
        v = doc.get(name)
        return clean(v, 64).replace("|", " ") if isinstance(v, str) else ""
    ip = field("ip")
    try:
        ip = str(ipaddress.ip_address(ip))
    except ValueError:
        ip = ""
    print("%d|%s|%s|%s" % (1 if ok else 0, ip, field("country"), field("city")))


def build_parser():
    p = argparse.ArgumentParser(prog="mullvad-netns-relays", add_help=True)
    sub = p.add_subparsers(dest="cmd", required=True)

    def rel(sp):
        sp.add_argument("--relays", required=True)
    s = sub.add_parser("merge")
    s.add_argument("--v2", required=True)
    s.add_argument("--www", required=True)
    s.add_argument("--out-dir", required=True)
    s.add_argument("--now")
    s.add_argument("--min-relays", type=int, default=50)
    s.set_defaults(fn=cmd_merge)
    s = sub.add_parser("exists"); rel(s)
    s.add_argument("host"); s.set_defaults(fn=cmd_exists)
    s = sub.add_parser("peer"); rel(s)
    s.add_argument("host"); s.add_argument("--exit"); s.set_defaults(fn=cmd_peer)
    s = sub.add_parser("pick"); rel(s)
    s.add_argument("location"); s.add_argument("--exclude"); s.add_argument("--seed")
    s.add_argument("--multihop", action="store_true")
    s.set_defaults(fn=cmd_pick)
    s = sub.add_parser("substitute"); rel(s)
    s.add_argument("host"); s.add_argument("--exclude"); s.add_argument("--seed")
    s.add_argument("--multihop", action="store_true"); s.set_defaults(fn=cmd_substitute)
    s = sub.add_parser("failover-pick"); rel(s)
    s.add_argument("--current", required=True)
    s.add_argument("--scope", choices=["city", "country"], required=True)
    s.add_argument("--exclude"); s.set_defaults(fn=cmd_failover_pick)
    s = sub.add_parser("cycle"); rel(s)
    s.add_argument("--current", required=True)
    s.add_argument("direction", choices=["next", "prev"]); s.set_defaults(fn=cmd_cycle)
    s = sub.add_parser("probe-parse"); s.set_defaults(fn=cmd_probe_parse)
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        args.fn(args)
    except Fail as exc:
        print("mullvad-netns-relays: %s" % exc, file=sys.stderr)
        return exc.code
    return 0


if __name__ == "__main__":
    sys.exit(main())
