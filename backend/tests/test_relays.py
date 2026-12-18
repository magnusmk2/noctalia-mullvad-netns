import copy
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
import warnings

warnings.simplefilter("ignore", ResourceWarning)
sys.dont_write_bytecode = True  # keep __pycache__ out of the source tree (before the helper is loaded)
HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(os.path.dirname(HERE), "mullvad-netns-relays.py")
spec = importlib.util.spec_from_file_location("relays", HELPER)
relays = importlib.util.module_from_spec(spec)
spec.loader.exec_module(relays)


def fx(name):
    with open(os.path.join(HERE, "fixtures", name)) as fh:
        return json.load(fh)


def run(*args, stdin=None):
    p = subprocess.run([sys.executable, "-I", HELPER, *args], input=stdin,
                       capture_output=True, text=True)
    return p.returncode, p.stdout.strip(), p.stderr.strip()


class Base(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.out = cls.tmp.name
        rc, _, err = run("merge", "--v2", os.path.join(HERE, "fixtures/v2.json"),
                         "--www", os.path.join(HERE, "fixtures/www.json"),
                         "--out-dir", cls.out, "--now", "1700000000")
        assert rc == 0, err
        cls.json = os.path.join(cls.out, "relays.json")
        cls.doc = json.load(open(cls.json))

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def host(self, cc, city, n):
        return "%s-%s-wg-%03d" % (cc, city, n)


class MergeTests(Base):
    def test_counts_and_files(self):
        self.assertEqual(len(self.doc["relays"]), 60)
        for f in ("relays.json", "relays.tsv"):
            self.assertEqual(os.stat(os.path.join(self.out, f)).st_mode & 0o777, 0o644)

    def test_tsv_contract(self):
        lines = open(os.path.join(self.out, "relays.tsv")).read().split("\n")
        self.assertEqual(lines[0], "#v1\tfetched=1700000000")
        self.assertEqual(lines[-1], "")
        rows = [l.split("\t") for l in lines[1:-1]]
        self.assertEqual(len(rows), 60)
        self.assertTrue(all(len(r) == 12 for r in rows))
        keys = [(r[2], r[4], r[0]) for r in rows]
        self.assertEqual(keys, sorted(keys))
        self.assertEqual(rows[0][2], "Ireland")
        r = next(r for r in rows if r[0] == "se-sto-wg-007")
        self.assertEqual(r[5], "0")            # inactive
        self.assertIn(r[9], "01")
        self.assertIn(r[10], "01")
        self.assertTrue(r[11].isdigit())

    def test_merge_fields(self):
        r = next(r for r in self.doc["relays"] if r["hostname"] == "nl-ams-wg-001")
        www = next(x for x in fx("www.json") if x["hostname"] == "nl-ams-wg-001")
        self.assertEqual(r["multihop_port"], www["multihop_port"])
        self.assertEqual(r["country_name"], "Netherlands")
        self.assertEqual(r["ipv4_addr_in"], "185.65.134.21")
        self.assertEqual(len(r["public_key"]), 44)

    def test_control_chars_stripped(self):
        v2, www = fx("v2.json"), fx("www.json")
        v2["wireguard"]["relays"][0]["provider"] = "Evil\tHost\nName"
        doc = relays.merge(v2, www, 1, 50)
        self.assertEqual(doc["relays"][0]["provider"] if doc["relays"][0]["hostname"] == v2["wireguard"]["relays"][0]["hostname"] else
                         next(r for r in doc["relays"] if r["hostname"] == v2["wireguard"]["relays"][0]["hostname"])["provider"],
                         "Evil Host Name")
        self.assertNotIn("\n", relays.to_tsv(doc).split("\n", 1)[1].split("\n")[0])

    def test_too_few_relays_keeps_old(self):
        with tempfile.TemporaryDirectory() as d:
            v2 = fx("v2.json")
            v2["wireguard"]["relays"] = v2["wireguard"]["relays"][:10]
            p2, pw = os.path.join(d, "v2"), os.path.join(d, "www")
            json.dump(v2, open(p2, "w"))
            json.dump(fx("www.json"), open(pw, "w"))
            out = os.path.join(d, "out")
            os.mkdir(out)
            open(os.path.join(out, "relays.tsv"), "w").write("old")
            rc, _, err = run("merge", "--v2", p2, "--www", pw, "--out-dir", out)
            self.assertEqual(rc, 1)
            self.assertIn("need 50", err)
            self.assertEqual(open(os.path.join(out, "relays.tsv")).read(), "old")
            self.assertFalse(os.path.exists(os.path.join(out, "relays.json")))

    def test_bad_structure(self):
        for bad in ({}, {"locations": {}, "wireguard": {}}, [], {"locations": [], "wireguard": {"relays": []}}):
            with self.assertRaises(relays.Fail):
                relays.merge(bad, fx("www.json"), 1, 1)
        with self.assertRaises(relays.Fail):
            relays.merge(fx("v2.json"), {"x": 1}, 1, 1)

    def test_weird_hostnames_skipped(self):
        v2, www = fx("v2.json"), fx("www.json")
        base = v2["wireguard"]["relays"][0]
        for h in ("../etc", "SE-STO-wg-001", "se-sto-wg-001;id", "se-sto-wg-", "x"):
            b = copy.deepcopy(base)
            b["hostname"] = h
            v2["wireguard"]["relays"].append(b)
        # 5 bad of 65 is more than 5%: rejected outright
        with self.assertRaises(relays.Fail):
            relays.merge(v2, www, 1, 50)
        v2["wireguard"]["relays"] = v2["wireguard"]["relays"][:61]   # 60 good + 1 bad
        self.assertEqual(len(relays.merge(v2, www, 1, 50)["relays"]), 60)

    def test_bad_types_and_duplicates(self):
        for mutate in (lambda r: r.update(public_key="short"),
                       lambda r: r.update(ipv4_addr_in="999.1.1.1"),
                       lambda r: r.update(active="yes"),
                       lambda r: r.update(weight=-1),
                       lambda r: r.update(location="xx-yyy")):
            v2 = fx("v2.json")
            mutate(v2["wireguard"]["relays"][5])
            doc = relays.merge(v2, fx("www.json"), 1, 50)
            self.assertEqual(len(doc["relays"]), 59)
        v2 = fx("v2.json")
        v2["wireguard"]["relays"][6]["hostname"] = v2["wireguard"]["relays"][5]["hostname"]
        v2["wireguard"]["relays"][6]["location"] = v2["wireguard"]["relays"][5]["location"]
        self.assertEqual(len(relays.merge(v2, fx("www.json"), 1, 50)["relays"]), 59)

    def test_bad_multihop_port_is_skipped(self):
        www = fx("www.json")
        www[0]["multihop_port"] = 99999
        self.assertEqual(len(relays.merge(fx("v2.json"), www, 1, 50)["relays"]), 59)


class AddressAndPairTests(Base):
    def test_non_global_endpoints_rejected(self):
        for bad in ("10.1.2.3", "192.168.0.9", "127.0.0.1", "169.254.1.1", "224.0.0.1",
                    "0.0.0.0", "100.64.0.5", "198.51.100.7"):
            v2 = fx("v2.json")
            v2["wireguard"]["relays"][5]["ipv4_addr_in"] = bad
            self.assertEqual(len(relays.merge(v2, fx("www.json"), 1, 50)["relays"]), 59, bad)

    def test_pair_written_tsv_last_without_leftovers(self):
        with tempfile.TemporaryDirectory() as d:
            order = []
            real = os.replace
            relays.os.replace = lambda a, b: (order.append(os.path.basename(b)), real(a, b))[1]
            try:
                relays.write_pair([(os.path.join(d, "relays.json"), "{}\n"),
                                   (os.path.join(d, "relays.tsv"), "#v1\n")])
            finally:
                relays.os.replace = real
            self.assertEqual(order, ["relays.json", "relays.tsv"])
            self.assertEqual(sorted(os.listdir(d)), ["relays.json", "relays.tsv"])

    def test_pair_failure_leaves_old_files_and_no_temps(self):
        with tempfile.TemporaryDirectory() as d:
            for f in ("relays.json", "relays.tsv"):
                open(os.path.join(d, f), "w").write("old")
            with self.assertRaises(OSError):
                # second path's directory does not exist: its temp cannot be created
                relays.write_pair([(os.path.join(d, "relays.json"), "new"),
                                   (os.path.join(d, "nope", "relays.tsv"), "new")])
            self.assertEqual(open(os.path.join(d, "relays.json")).read(), "old")
            self.assertEqual(sorted(os.listdir(d)), ["relays.json", "relays.tsv"])


class SubstituteTests(Base):
    def sub(self, *a):
        return run("substitute", "--relays", self.json, *a)

    def test_self_when_active(self):
        self.assertEqual(self.sub("ie-dub-wg-001"), (0, "ie-dub-wg-001 self", ""))

    def test_inactive_goes_to_same_city(self):
        rc, out, _ = self.sub("ie-dub-wg-007")          # inactive in the fixture
        host, scope = out.split()
        self.assertEqual((rc, scope), (0, "city"))
        self.assertTrue(host.startswith("ie-dub-wg-"))
        self.assertNotIn(host[-3:], ("007", "014"))

    def test_missing_from_list_uses_hostname_prefix(self):
        rc, out, _ = self.sub("ie-dub-wg-999")
        self.assertEqual((rc, out.split()[1]), (0, "city"))

    def test_city_empty_falls_to_country(self):
        with open(self.json) as fh:
            doc = json.load(fh)
        for r in doc["relays"]:
            if r["city_code"] == "sto":
                r["active"] = False
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "r.json")
            with open(p, "w") as fh:
                json.dump(doc, fh)
            rc, out, _ = run("substitute", "--relays", p, "se-sto-wg-001")
        host, scope = out.split()
        self.assertEqual((rc, scope), (0, "country"))
        self.assertTrue(host.startswith("se-got-wg-"))

    def test_never_leaves_the_country(self):
        rc, _, err = self.sub("fr-par-wg-001")          # no French relays at all
        self.assertEqual(rc, 3)
        self.assertIn("no usable relay", err)

    def test_exclude_and_multihop(self):
        rc, out, _ = self.sub("nl-rtm-wg-001", "--exclude", "nl-rtm-wg-001")
        self.assertEqual(rc, 0)
        self.assertNotEqual(out.split()[0], "nl-rtm-wg-001")
        # ie-dub-wg-004 is active but has no multihop port
        rc, out, _ = self.sub("ie-dub-wg-004", "--multihop")
        self.assertEqual(rc, 0)
        self.assertNotEqual(out.split()[0], "ie-dub-wg-004")
        r = next(x for x in self.doc["relays"] if x["hostname"] == out.split()[0])
        self.assertTrue(r["multihop_port"])

    def test_pick_multihop_only(self):
        for seed in range(8):
            rc, out, _ = run("pick", "--relays", self.json, "ie-dub", "--multihop", "--seed", str(seed))
            self.assertEqual(rc, 0)
            self.assertTrue(next(x for x in self.doc["relays"] if x["hostname"] == out)["multihop_port"])


class PeerTests(Base):
    def peer(self, *a):
        return run("peer", "--relays", self.json, *a)

    def test_single(self):
        rc, out, _ = self.peer("nl-ams-wg-001")
        r = next(r for r in self.doc["relays"] if r["hostname"] == "nl-ams-wg-001")
        self.assertEqual(rc, 0)
        self.assertIn("[Peer]", out)
        self.assertIn("PublicKey = " + r["public_key"], out)
        self.assertIn("Endpoint = %s:51820" % r["ipv4_addr_in"], out)
        self.assertIn("AllowedIPs = 0.0.0.0/0, ::/0", out)
        self.assertNotIn("PrivateKey", out)

    def test_multihop(self):
        rc, out, _ = self.peer("nl-ams-wg-001", "--exit", "se-sto-wg-001")
        e = next(r for r in self.doc["relays"] if r["hostname"] == "nl-ams-wg-001")
        x = next(r for r in self.doc["relays"] if r["hostname"] == "se-sto-wg-001")
        self.assertEqual(rc, 0)
        self.assertIn("Endpoint = %s:%d" % (e["ipv4_addr_in"], x["multihop_port"]), out)
        self.assertIn("PublicKey = " + x["public_key"], out)

    def test_errors(self):
        self.assertEqual(self.peer("zz-nop-wg-001")[0], 1)       # unknown
        self.assertEqual(self.peer("se-sto-wg-007")[0], 1)       # inactive
        self.assertEqual(self.peer("bad host")[0], 1)
        self.assertEqual(self.peer("nl-ams-wg-001", "--exit", "nl-ams-wg-001")[0], 1)
        self.assertEqual(self.peer("nl-ams-wg-001", "--exit", "se-sto-wg-004")[0], 1)  # no multihop port
        self.assertEqual(self.peer("nl-ams-wg-001", "--exit", "se-sto-wg-007")[0], 1)  # inactive exit

    def test_exists(self):
        self.assertEqual(run("exists", "--relays", self.json, "se-sto-wg-007")[0], 0)
        self.assertEqual(run("exists", "--relays", self.json, "se-sto-wg-099")[0], 3)
        self.assertEqual(run("exists", "--relays", self.json, "../x")[0], 3)


class PickTests(Base):
    def pick(self, *a):
        return run("pick", "--relays", self.json, *a)

    def test_location_and_determinism(self):
        outs = {self.pick("se-sto", "--seed", str(s))[1] for s in range(30)}
        self.assertTrue(outs)
        self.assertTrue(all(o.startswith("se-sto-") for o in outs))
        self.assertNotIn("se-sto-wg-007", outs)
        self.assertEqual(self.pick("nl", "--seed", "5"), self.pick("nl", "--seed", "5"))
        self.assertTrue(all(self.pick("nl", "--seed", str(s))[1].startswith("nl-") for s in range(10)))

    def test_exclude_and_none(self):
        every = ",".join(r["hostname"] for r in self.doc["relays"] if r["city_code"] == "rtm")
        self.assertEqual(self.pick("nl-rtm", "--exclude", every)[0], 3)
        self.assertEqual(self.pick("zz")[0], 3)
        self.assertEqual(self.pick("nl; id")[0], 2)
        self.assertEqual(self.pick("../x")[0], 2)

    def test_weighting(self):
        rs = [r for r in self.doc["relays"] if r["city_code"] == "rtm" and r["active"]]
        rs[0] = dict(rs[0], weight=100000)
        for r in rs[1:]:
            r["weight"] = 1
        rng = relays.random.Random(1)
        picks = [relays.weighted(rs, rng)["hostname"] for _ in range(200)]
        self.assertGreater(picks.count(rs[0]["hostname"]), 190)
        for r in rs:
            r["weight"] = 0
        self.assertIn(relays.weighted(rs, rng)["hostname"], [r["hostname"] for r in rs])


class FailoverTests(Base):
    def fp(self, cur, scope, ex=""):
        a = ["failover-pick", "--relays", self.json, "--current", cur, "--scope", scope]
        if ex:
            a += ["--exclude", ex]
        return run(*a)

    def test_same_city_first(self):
        rc, out, _ = self.fp("se-sto-wg-001", "city")
        self.assertEqual((rc, out), (0, "se-sto-wg-002"))
        rc, out, _ = self.fp("se-sto-wg-001", "country", "se-sto-wg-002")
        self.assertEqual(out, "se-sto-wg-003")

    def test_skips_inactive_and_wraps(self):
        self.assertEqual(self.fp("se-sto-wg-006", "city")[1], "se-sto-wg-008")  # 007 inactive
        self.assertEqual(self.fp("se-sto-wg-014", "city")[1], "se-sto-wg-001")

    def test_scope(self):
        ex = ",".join(r["hostname"] for r in self.doc["relays"] if r["city_code"] == "rtm")
        self.assertEqual(self.fp("nl-rtm-wg-001", "city", ex)[0], 3)
        rc, out, _ = self.fp("nl-rtm-wg-001", "country", ex)
        self.assertEqual(rc, 0)
        self.assertTrue(out.startswith("nl-ams-"))

    def test_none_left(self):
        ex = ",".join(r["hostname"] for r in self.doc["relays"] if r["country_code"] == "nl")
        self.assertEqual(self.fp("nl-ams-wg-001", "country", ex)[0], 3)
        self.assertEqual(self.fp("zz-xx-wg-001", "city")[0], 3)


class CycleTests(Base):
    def cyc(self, cur, d):
        return run("cycle", "--relays", self.json, "--current", cur, d)

    def test_next_prev(self):
        self.assertEqual(self.cyc("nl-rtm-wg-001", "next")[1], "nl-rtm-wg-002")
        self.assertEqual(self.cyc("nl-rtm-wg-001", "prev")[1], "nl-rtm-wg-004")
        self.assertEqual(self.cyc("nl-rtm-wg-004", "next")[1], "nl-rtm-wg-001")
        self.assertEqual(self.cyc("se-sto-wg-006", "next")[1], "se-sto-wg-008")
        self.assertEqual(self.cyc("se-sto-wg-008", "prev")[1], "se-sto-wg-006")

    def test_inactive_current_and_unknown(self):
        self.assertEqual(self.cyc("se-sto-wg-007", "next")[1], "se-sto-wg-008")
        self.assertEqual(self.cyc("se-sto-wg-007", "prev")[1], "se-sto-wg-006")
        self.assertEqual(self.cyc("zz-xx-wg-001", "next")[0], 3)


class ProbeTests(unittest.TestCase):
    def test_parse(self):
        rc, out, _ = run("probe-parse", stdin='{"mullvad_exit_ip": true, "ip": "192.0.2.7", "country": "Sw|eden", "city": "Sto\\nckholm"}')
        self.assertEqual((rc, out), (0, "1|192.0.2.7|Sw eden|Sto ckholm"))
        rc, out, _ = run("probe-parse", stdin='{"mullvad_exit_ip": false, "ip": "evil"}')
        self.assertEqual(out, "0|||")
        self.assertEqual(run("probe-parse", stdin="nope")[0], 1)


if __name__ == "__main__":
    unittest.main()
