--!strict
-- Unit tests for relays.luau. Run from the repository root:
--   luau mullvad-netns/tests/relays_test.luau

local R = require("../relays")
local fixture = require("./fixtures/relays_tsv")

local passed, failed = 0, 0
local function eq(name: string, got: any, want: any)
  if got == want then
    passed += 1
  else
    failed += 1
    print(("FAIL: %s (got %s, want %s)"):format(name, tostring(got), tostring(want)))
  end
end
local function ok(name: string, cond: boolean) eq(name, cond, true) end

local lf = table.concat(fixture, "\n") .. "\n"
local crlf = table.concat(fixture, "\r\n") .. "\r\n"

-- parseTsv
local list = R.parseTsv(lf)
eq("fetched", list.fetched, 1796600000)
eq("relay count", #list.relays, 28)
eq("skipped", list.skipped, 2)
eq("no error", list.error, nil)
eq("first host", list.relays[1].hostname, "ie-dub-wg-001")
ok("flags boolean", list.relays[1].active and list.relays[1].owned and list.relays[1].daita and list.relays[1].multihop)
eq("inactive parsed", list.relays[3].active, false)
eq("weight", list.relays[1].weight, 100)
local c = R.parseTsv(crlf)
eq("crlf count", #c.relays, 28)
eq("crlf skipped", c.skipped, 2)
eq("crlf host clean", c.relays[1].ip, "185.1.1.1")
eq("no trailing newline", #R.parseTsv((lf:gsub("\n$", ""))).relays, 28)
eq("empty file", R.parseTsv("").error, "empty")
eq("nil file", R.parseTsv(nil).error, "empty")
eq("wrong version", R.parseTsv("#v2\tfetched=1\n").error, "unsupported header")
eq("wrong version no relays", #R.parseTsv("#v2\tfetched=1\n").relays, 0)
eq("header only", #R.parseTsv("#v1\tfetched=5\n").relays, 0)
eq("header only fetched", R.parseTsv("#v1\tfetched=5\n").fetched, 5)
eq("bad flag skipped", R.parseTsv("#v1\tfetched=5\nnl-ams-wg-001\tnl\tN\tams\tA\t2\t0\tx\t1.1.1.1\t0\t0\t1\n").skipped, 1)
eq("bad weight skipped", R.parseTsv("#v1\tfetched=5\nnl-ams-wg-001\tnl\tN\tams\tA\t1\t0\tx\t1.1.1.1\t0\t0\tabc\n").skipped, 1)
eq("extra field skipped", R.parseTsv("#v1\tfetched=5\nnl-ams-wg-001\tnl\tN\tams\tA\t1\t0\tx\t1.1.1.1\t0\t0\t1\textra\n").skipped, 1)
eq("blank lines ignored", R.parseTsv("#v1\tfetched=5\n\n\n").skipped, 0)

-- providers
local provs = R.providers(list.relays)
eq("providers sorted", table.concat(provs, ","), "31173,Blix,Creanova,DataPacket,M247,mullvad")
eq("providers empty", #R.providers({}), 0)

-- pinFirst
do
  local t = R.buildTree(list.relays, { query = "" })
  local p = R.pinFirst(t, "se", nil)
  eq("pin: country moved first", p[1].code, "se")
  eq("pin: others keep order", p[2].code .. p[3].code, "ienl")
  eq("pin: input unchanged", t[1].code, "ie")
  local nlCities = t[2].cities
  local lastCity = nlCities[#nlCities].code
  local p2 = R.pinFirst(t, "nl", lastCity)
  eq("pin: city moved first", p2[1].cities[1].code, lastCity)
  eq("pin: city count kept", #p2[1].cities, #nlCities)
  eq("pin: input cities unchanged", t[2].cities[#nlCities].code, lastCity)
  eq("pin: nil keeps order", R.pinFirst(t, nil, nil)[1].code, "ie")
  eq("pin: unknown keeps order", R.pinFirst(t, "zz", "x")[1].code, "ie")
  eq("pin: empty tree", #R.pinFirst({}, "nl", "ams"), 0)
end

-- buildTree
local tree = R.buildTree(list.relays, { query = "" })
eq("countries", #tree, 3)
eq("order ie first", tree[1].code, "ie")
eq("order nl second", tree[2].code, "nl")
eq("order se third", tree[3].code, "se")
eq("active only default count ie", tree[1].count, 6)
eq("ie activeCount", tree[1].activeCount, 6)
eq("ie cities", #tree[1].cities, 2)
eq("dub active relays", #tree[1].cities[1].relays, 3)
eq("nl count", tree[2].count, 10)
local all = R.buildTree(list.relays, { activeOnly = false })
eq("all ie count", all[1].count, 7)
eq("all ie activeCount", all[1].activeCount, 6)
eq("all nl count", all[2].count, 11)
eq("all se count", all[3].count, 10)
eq("all se activeCount", all[3].activeCount, 9)
eq("no filter arg", #R.buildTree(list.relays, nil), 3)
local owned = R.buildTree(list.relays, { ownedOnly = true })
local ownedTotal = 0
for _, ct in ipairs(owned) do ownedTotal += ct.count end
eq("owned active total", ownedTotal, 2 + 3 + 3 + 4)
local prov = R.buildTree(list.relays, { provider = "Creanova" })
eq("provider filter countries", #prov, 1)
eq("provider filter count", prov[1].count, 5)
local q = R.buildTree(list.relays, { query = "NETHER" })
eq("query country name ci", #q, 1)
eq("query includes all cities", #q[1].cities, 2)
eq("query country count", q[1].count, 10)
eq("query country code", R.buildTree(list.relays, { query = "se" })[1].code, "se")
local city = R.buildTree(list.relays, { query = "rotterdam" })
eq("query city", #city, 1)
eq("query city only that city", #city[1].cities, 1)
eq("query city code", R.buildTree(list.relays, { query = "cor" })[1].cities[1].code, "cor")
local host = R.buildTree(list.relays, { query = "nl-ams-wg-004" })
eq("query hostname", host[1].count, 1)
eq("query provider ci", R.buildTree(list.relays, { query = "blix" })[1].count, 3)
eq("query none", #R.buildTree(list.relays, { query = "zzzz" }), 0)
eq("query + inactive hidden", R.buildTree(list.relays, { query = "nl-ams-wg-005" }) [1], nil)
eq("query + inactive shown", R.buildTree(list.relays, { query = "nl-ams-wg-005", activeOnly = false })[1].count, 1)
eq("empty list", #R.buildTree({}, {}), 0)

-- parseKeyValue / parseStatus / parseWindow
local kv = R.parseKeyValue("a=1\r\nb=two words\n\nbad line\nc=\n=x\nd=e=f\n")
eq("kv a", kv.a, "1")
eq("kv spaces", kv.b, "two words")
eq("kv empty value", kv.c, "")
eq("kv first equals", kv.d, "e=f")
eq("kv ignores junk", kv["bad line"], nil)
eq("kv nil", next(R.parseKeyValue(nil)), nil)
local st = R.parseStatus("state=up\nhealthy=yes\nhandshake_age=12\nrelays_fetched=1796600000\nname=nl-ams-wg-004\nmode=multihop\nentry=ie-dub-wg-001\n")
eq("status state", st.state, "up")
eq("status handshake number", st.handshake_age, 12)
eq("status fetched number", st.relays_fetched, 1796600000)
eq("status mode", st.mode, "multihop")
local empty = R.parseStatus("")
eq("default state", empty.state, "down")
eq("default healthy", empty.healthy, "no")
eq("default mode", empty.mode, "single")
eq("default handshake", empty.handshake_age, -1)
eq("default fetched", empty.relays_fetched, nil)
eq("bad number", R.parseStatus("handshake_age=abc\n").handshake_age, -1)
eq("status nil", R.parseStatus(nil).state, "down")
local w = R.parseWindow("focused=vpn\nleaks=2\n")
eq("window focused", w.focused, "vpn")
eq("window leaks", w.leaks, "2")
eq("window defaults", R.parseWindow(nil).focused, "na")
eq("window default leaks", R.parseWindow(nil).leaks, "0")

-- shortLabel
local byHost: { [string]: R.Relay } = {}
for _, r in ipairs(list.relays) do byHost[r.hostname] = r end
eq("label single", R.shortLabel(R.parseStatus("state=up\nname=nl-ams-wg-004\n"), byHost), "NL-AMS-004")
eq("label no map", R.shortLabel(R.parseStatus("state=up\nname=nl-ams-wg-004\n"), nil), "NL-AMS-004")
eq("label legacy", R.shortLabel(R.parseStatus("state=up\nname=ie-dub-001\n"), byHost), "IE-DUB-001")
eq("label odd legacy", R.shortLabel(R.parseStatus("state=up\nname=mytunnel\n"), byHost), "MYTUNNEL")
eq("label multihop", R.shortLabel(R.parseStatus("state=up\nmode=multihop\nentry=ie-dub-wg-001\nname=nl-ams-wg-004\n"), byHost), "IE\u{2192}NL")
eq("label multihop unknown host", R.shortLabel(R.parseStatus("state=up\nmode=multihop\nentry=se-xxx-wg-001\nname=nl-ams-wg-004\n"), byHost), "SE\u{2192}NL")
eq("label multihop missing entry", R.shortLabel(R.parseStatus("state=up\nmode=multihop\nname=nl-ams-wg-004\n"), byHost), "NL-AMS-004")
eq("label down", R.shortLabel(R.parseStatus("state=down\nname=nl-ams-wg-004\n"), byHost), "off")
eq("label none", R.shortLabel(R.parseStatus("state=up\nname=none\n"), byHost), "off")
eq("label empty status", R.shortLabel(R.parseStatus(""), byHost), "off")

-- healthView (v1 precedence)
local function hv(s: string, wnd: string, label: string?)
  return R.healthView(R.parseStatus(s), R.parseWindow(wnd), label)
end
local h = hv("healthy=yes\nlabel=NL-AMS-004\n", "")
eq("healthy glyph", h.glyph, "shield")
eq("healthy color", h.color, "primary")
eq("healthy text", h.text, "NL-AMS-004")
h = hv("healthy=waiting\n", "")
eq("waiting color", h.color, "secondary")
eq("waiting glyph", h.glyph, "shield-off")
eq("waiting text default", h.text, "off")
h = hv("healthy=no\n", "")
eq("bad color", h.color, "error")
h = hv("healthy=yes\n", "leaks=1\n")
eq("leaks text", h.text, "OFF")
eq("leaks color", h.color, "error")
eq("leaks glyph", h.glyph, "shield-off")
h = hv("healthy=yes\n", "focused=leak\n")
eq("focused leak", h.text, "OFF")
h = hv("healthy=yes\n", "focused=direct\n")
eq("direct text", h.text, "direct")
eq("direct color", h.color, "secondary")
eq("direct glyph", h.glyph, "shield-off")
h = hv("healthy=yes\nlabel=X\n", "focused=vpn\n")
eq("vpn focused ok", h.color, "primary")
eq("vpn focused text", h.text, "X")
h = hv("healthy=yes\n", "focused=vpn\n")
eq("vpn focused default text", h.text, "VPN")
h = hv("healthy=no\n", "focused=vpn\n")
eq("vpn focused but tunnel bad", h.color, "error")
h = hv("healthy=waiting\nlabel=Q\n", "focused=vpn\n")
eq("vpn focused waiting", h.color, "secondary")
eq("label override", hv("healthy=yes\nlabel=a\n", "", "B").text, "B")
eq("leak beats direct", hv("healthy=yes\n", "leaks=1\nfocused=direct\n").text, "OFF")

-- favourites and recents
local favs: { string } = {}
favs = R.toggleFavourite(favs, "server:nl-ams-wg-004")
favs = R.toggleFavourite(favs, "city:nl-ams")
favs = R.toggleFavourite(favs, "country:ie")
eq("fav added", #favs, 3)
ok("isFavourite", R.isFavourite(favs, "city:nl-ams"))
ok("not isFavourite", not R.isFavourite(favs, "city:ie-dub"))
local after = R.toggleFavourite(favs, "city:nl-ams")
eq("fav removed", #after, 2)
eq("toggle does not mutate", #favs, 3)
eq("invalid key not added", #R.toggleFavourite({}, "server:x; rm"), 0)
eq("bad kind not added", #R.toggleFavourite({}, "evil:nl"), 0)
eq("bad city not added", #R.toggleFavourite({}, "city:nl"), 0)
eq("bad country not added", #R.toggleFavourite({}, "country:nld"), 0)
eq("order kept", favs[1], "server:nl-ams-wg-004")
local rec: { string } = {}
rec = R.pushRecent(rec, "nl-ams-wg-001")
rec = R.pushRecent(rec, "ie")
rec = R.pushRecent(rec, "nl-ams-wg-001")
eq("recent dedup count", #rec, 2)
eq("recent most recent first", rec[1], "nl-ams-wg-001")
for i = 1, 8 do rec = R.pushRecent(rec, "se-sto-wg-00" .. i) end
eq("recent capped", #rec, 5)
eq("recent newest", rec[1], "se-sto-wg-008")
eq("recent custom max", #R.pushRecent(rec, "ie", 2), 2)
eq("recent invalid ignored", R.pushRecent({ "ie" }, "bad; id")[1], "ie")
eq("recent invalid length", #R.pushRecent({ "ie" }, "bad; id"), 1)
local text = R.serializeList(favs)
eq("serialize format", text, "server:nl-ams-wg-004\ncity:nl-ams\ncountry:ie\n")
eq("roundtrip favs", table.concat(R.deserializeFavourites(text), "|"), table.concat(favs, "|"))
local dirty = R.deserializeFavourites("server:nl-ams-wg-004\r\nbogus\n\ncity:nl-ams\nserver:nl-ams-wg-004\nserver:a b\ncountry:IE\n")
eq("deserialize validates, dedups", table.concat(dirty, "|"), "server:nl-ams-wg-004|city:nl-ams")
eq("deserialize nil", #R.deserializeFavourites(nil), 0)
eq("recents roundtrip", table.concat(R.deserializeRecents(R.serializeList(rec)), "|"), table.concat(rec, "|"))
eq("recents validate", table.concat(R.deserializeRecents("ie\nnl-ams\nnl-ams-wg-001\n$(x)\nUS\n"), "|"), "ie|nl-ams|nl-ams-wg-001")

-- latency
local cache: { [string]: R.Latency } = {}
R.recordLatency(cache, "nl-ams-wg-001", 30, 1000)
R.recordLatency(cache, "nl-ams-wg-002", 12.5, 1000)
R.recordLatency(cache, "nl-ams-wg-005", 1, 1000) -- inactive
R.recordLatency(cache, "nl-ams-wg-003", 5, 100) -- stale
eq("latency fresh", R.latencyFor(cache, "nl-ams-wg-001", 1100), 30)
eq("latency at ttl", R.latencyFor(cache, "nl-ams-wg-001", 1600), 30)
eq("latency stale", R.latencyFor(cache, "nl-ams-wg-001", 1601), nil)
eq("latency custom ttl", R.latencyFor(cache, "nl-ams-wg-001", 1100, 50), nil)
eq("latency missing", R.latencyFor(cache, "x", 1100), nil)
eq("fastest", R.fastest(list.relays, cache, 1100), "nl-ams-wg-002")
eq("fastest skips inactive and stale", R.fastest(list.relays, cache, 1100) ~= "nl-ams-wg-005", true)
eq("fastest none fresh", R.fastest(list.relays, cache, 99999), nil)
eq("fastest empty", R.fastest({}, cache, 1100), nil)
eq("ping ok", R.parsePing("64 bytes from 1.2.3.4: icmp_seq=1 ttl=57 time=12.3 ms\n"), 12.3)
eq("ping int", R.parsePing("... time=52 ms"), 52)
eq("ping sub-ms", R.parsePing("... time<1 ms"), 1)
eq("ping loss", R.parsePing("PING 1.2.3.4\n--- 1 packets transmitted, 0 received, 100% packet loss\n"), nil)
eq("ping empty", R.parsePing(""), nil)
eq("ping nil", R.parsePing(nil), nil)

-- flag
eq("flag nl", R.flag("nl"), "\u{1F1F3}\u{1F1F1}")
eq("flag upper", R.flag("IE"), "\u{1F1EE}\u{1F1EA}")
eq("flag fallback", R.flag("xyz"), "XYZ")
eq("flag digits", R.flag("1a"), "1A")
eq("flag nil", R.flag(nil), "")

-- validation
for _, s in ipairs({ "nl-ams-wg-001", "se-sto-wg-12", "ie-dub-wg-a-b" }) do ok("validHost " .. s, R.validHost(s)) end
local badHosts = { "nl-ams-wg-001; rm -rf /", "../x", "nl ams wg 001", "NL-AMS-WG-001", "nl-ams-wg-", "nl-ams-001", "", "nl-ams-wg-001\n", "$(id)", "nl-ams-wg-001 ", "-nl-ams-wg-1", "nl-ams-wg-001|x", "nl-ams-wg-`id`" }
for _, s in ipairs(badHosts) do ok("invalid host " .. s, not R.validHost(s)) end
ok("validHost non-string", not R.validHost(5))
ok("validHost nil", not R.validHost(nil))
for _, s in ipairs({ "nl", "nl-ams", "se-sto2" }) do ok("validLocation " .. s, R.validLocation(s)) end
for _, s in ipairs({ "NL", "n", "nl-", "nl-ams-wg", "nl ams", "nl;ls", "../nl", "", "nl-ams\n", "nl-AMS" }) do ok("invalid location " .. s, not R.validLocation(s)) end
for _, s in ipairs({ "nl-a", "nl-abcdefghi", "nl-abcdefgh9" }) do ok("city length bound " .. s, not R.validLocation(s)) end
for _, s in ipairs({ "nl-ab", "nl-abcdefgh" }) do ok("city length edge " .. s, R.validLocation(s)) end

-- commandFor
local B = "sudo -n /usr/local/sbin/mullvad-netns"
for _, a in ipairs({ "up", "down", "reconnect", "check", "relays-refresh" }) do
  eq("cmd " .. a, R.commandFor(a, {}), B .. " " .. a)
  eq("cmd " .. a .. " nil args", R.commandFor(a), B .. " " .. a)
  eq("cmd " .. a .. " rejects args", R.commandFor(a, { "x" }), nil)
end
eq("use", R.commandFor("use", { "nl-ams-wg-001" }), B .. " use nl-ams-wg-001")
eq("use injection", R.commandFor("use", { "nl-ams-wg-001; rm -rf /" }), nil)
eq("use traversal", R.commandFor("use", { "../x" }), nil)
eq("use spaces", R.commandFor("use", { "nl ams" }), nil)
eq("use uppercase", R.commandFor("use", { "NL-AMS-WG-001" }), nil)
eq("use no arg", R.commandFor("use", {}), nil)
eq("use extra arg", R.commandFor("use", { "nl-ams-wg-001", "x" }), nil)
eq("use non-string", R.commandFor("use", { 5 }), nil)
eq("use-location country", R.commandFor("use-location", { "nl" }), B .. " use-location nl")
eq("use-location city", R.commandFor("use-location", { "nl-ams" }), B .. " use-location nl-ams")
eq("use-location bad", R.commandFor("use-location", { "nl-ams;x" }), nil)
eq("use-location upper", R.commandFor("use-location", { "NL" }), nil)
eq("multihop", R.commandFor("multihop", { "ie-dub-wg-001", "nl-ams-wg-001" }), B .. " multihop ie-dub-wg-001 nl-ams-wg-001")
eq("multihop same", R.commandFor("multihop", { "ie-dub-wg-001", "ie-dub-wg-001" }), nil)
eq("multihop bad exit", R.commandFor("multihop", { "ie-dub-wg-001", "x && id" }), nil)
eq("multihop one arg", R.commandFor("multihop", { "ie-dub-wg-001" }), nil)
eq("cycle next", R.commandFor("cycle", { "next" }), B .. " cycle next")
eq("cycle prev", R.commandFor("cycle", { "prev" }), B .. " cycle prev")
eq("cycle bad", R.commandFor("cycle", { "sideways" }), nil)
eq("dns adguard", R.commandFor("set", { "dns", "adguard" }), B .. " set dns adguard")
eq("dns mullvad", R.commandFor("set", { "dns", "mullvad" }), B .. " set dns mullvad")
eq("dns block 1", R.commandFor("set", { "dns", "block:1" }), B .. " set dns block:1")
eq("dns block 63", R.commandFor("set", { "dns", "block:63" }), B .. " set dns block:63")
eq("dns block 0", R.commandFor("set", { "dns", "block:0" }), nil)
eq("dns block 64", R.commandFor("set", { "dns", "block:64" }), nil)
eq("dns block 01", R.commandFor("set", { "dns", "block:01" }), nil)
eq("dns block alpha", R.commandFor("set", { "dns", "block:a" }), nil)
eq("dns block injection", R.commandFor("set", { "dns", "block:1;id" }), nil)
eq("dns other", R.commandFor("set", { "dns", "8.8.8.8" }), nil)
eq("failover on", R.commandFor("set", { "failover", "on" }), B .. " set failover on")
eq("failover off", R.commandFor("set", { "failover", "off" }), B .. " set failover off")
eq("failover bad", R.commandFor("set", { "failover", "maybe" }), nil)
eq("scope city", R.commandFor("set", { "failover-scope", "city" }), B .. " set failover-scope city")
eq("scope country", R.commandFor("set", { "failover-scope", "country" }), B .. " set failover-scope country")
eq("scope bad", R.commandFor("set", { "failover-scope", "planet" }), nil)
eq("set unknown key", R.commandFor("set", { "key", "x" }), nil)
eq("unknown action", R.commandFor("rm", { "-rf" }), nil)
eq("action injection", R.commandFor("up; id", {}), nil)
eq("import-key not exposed", R.commandFor("import-key", {}), nil)

-- UI helpers
do
  local a = R.argvFor("use", { "nl-ams-wg-001" })
  eq("argvFor use", a and table.concat(a, " "), B .. " use nl-ams-wg-001")
  eq("argvFor first token", a and a[1], "sudo")
  eq("argvFor rejects", R.argvFor("use", { "x; id" }), nil)
  local p = R.pingArgv("193.1.1.1")
  eq("pingArgv", p and table.concat(p, " "), "ping -c1 -W1 -n 193.1.1.1")
  eq("pingArgv bad", R.pingArgv("1.1.1.1; id"), nil)
  eq("pingArgv range", R.pingArgv("300.1.1.1"), nil)
  eq("pingArgv flag", R.pingArgv("-f"), nil)
  eq("firstLine", R.firstLine("  boom\nsecond"), "boom")
  eq("firstLine empty", R.firstLine(nil), "")
  eq("limitLines short", R.limitLines("a\nb\n", 5), "a\nb")
  eq("limitLines cut", R.limitLines("1\n2\n3\n4", 2), "1\n2\n\u{2026} (2 more)")
  local hosts = { "a-b-wg-1", "a-b-wg-2", "a-b-wg-3" }
  eq("cycle next", R.cycleHost(hosts, "a-b-wg-1", "next"), "a-b-wg-2")
  eq("cycle wrap", R.cycleHost(hosts, "a-b-wg-3", "next"), "a-b-wg-1")
  eq("cycle prev wrap", R.cycleHost(hosts, "a-b-wg-1", "prev"), "a-b-wg-3")
  eq("cycle unknown next", R.cycleHost(hosts, "zz", "next"), "a-b-wg-1")
  eq("cycle unknown prev", R.cycleHost(hosts, nil, "prev"), "a-b-wg-3")
  eq("cycle empty", R.cycleHost({}, nil, "next"), nil)
  local servers = R.serversOf({ "city:nl-ams", "server:nl-ams-wg-001", "country:se", "server:bad host" })
  eq("serversOf", table.concat(servers, ","), "nl-ams-wg-001")
  local job = R.beginParse(lf)
  local steps = 0
  while not R.stepParse(job, 5) do steps += 1 end
  eq("chunked parse count", #job.result.relays, #list.relays)
  eq("chunked parse skipped", job.result.skipped, list.skipped)
  eq("chunked parse fetched", job.result.fetched, list.fetched)
  ok("chunked parse took several steps", steps >= 3)
  eq("beginParse bad header", R.beginParse("nope\n").result.error, "unsupported header")
  eq("beginParse empty", R.beginParse("").done, true)
end

-- Incremental parse: bounded work per step, same result as the whole-file parse.
do
  local job = R.beginParse(lf)
  eq("beginParse parses no rows", #job.result.relays, 0)
  eq("beginParse not done", job.done, false)
  local steps, maxRows = 0, 0
  while not R.stepParse(job, 5) do
    steps += 1
    maxRows = math.max(maxRows, job.rows)
  end
  eq("step consumes at most n rows", maxRows, 5)
  ok("several steps", steps >= 5)
  eq("chunked parse equals whole parse", #job.result.relays, 28)
  eq("chunked byHost", job.byHost["nl-ams-wg-001"] ~= nil, true)
  eq("chunked cityNames", job.cityNames["nl-ams"] ~= nil, true)
  eq("chunked countryNames", job.countryNames["nl"] ~= nil, true)
  eq("chunked cityRelays", #(job.cityRelays["nl-ams"] or {}) >= 1, true)
  ok("chunked providers", #R.jobProviders(job) > 0)
  local cj = R.beginParse(crlf)
  while not R.stepParse(cj, 3) do end
  eq("chunked CRLF", #cj.result.relays, 28)
  local nj = R.beginParse((lf:gsub("\n$", "")))
  while not R.stepParse(nj, 1) do end
  eq("chunked no trailing newline", #nj.result.relays, 28)
  eq("header only job done", R.beginParse("#v1\tfetched=5\n").done, true)
  eq("header only no newline done", R.beginParse("#v1\tfetched=5").done, true)
  eq("header CRLF ok", R.beginParse("#v1\tfetched=5\r\n").result.fetched, 5)
  local tj = R.beginTree(list.relays, { query = "nl" })
  local tsteps = 0
  while not R.stepTree(tj, 4) do tsteps += 1 end
  eq("tree job matches buildTree", #tj.countries, #R.buildTree(list.relays, { query = "nl" }))
  ok("tree built in several steps", tsteps >= 5)
end

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then error("tests failed") end
