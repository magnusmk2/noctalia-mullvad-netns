-- Widget behaviour tests; run through tests/panel_test.sh.

local failures, count = 0, 0
local function check(name, actual, expected)
  count += 1
  if actual ~= expected then
    failures += 1
    print(("FAIL %s\n  expected: %s\n  actual:   %s"):format(name, tostring(expected), tostring(actual)))
  end
end

local B = "sudo -n /usr/local/sbin/mullvad-netns"
local f = H.files
local STATUS = "/run/mullvad-netns/status"
local WINDOW = "/run/user/1000/mullvad-window"
local RELAYS = "/var/lib/mullvad-netns/relays.tsv"
local FAV = "/srv/data/favourites.txt"

local function kv(fields) return table.concat(fields, "\n") .. "\n" end
local UP = { "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=yes", "handshake_age=12", "mode=single",
  "exit_ip=193.2.2.1", "dns_mode=adguard", "failover=on", "relays_fetched=1796600000" }

local function tick()
  update()
  H.flush()
  update() -- applies parse steps
  H.flush()
end
local function settle()
  for _ = 1, 8 do tick() end
end
local function tooltip(key)
  for _, row in ipairs(H.bar.tooltip) do
    if row.key == key then return row.value end
  end
  return nil
end

f[STATUS] = kv(UP)
f[WINDOW] = "focused=na\nleaks=0\ndirect=0\nvpn=0\n"
f[RELAYS] = RELAYS_TSV
f[FAV] = ""

H.flush()
settle()
check("single glyph", H.bar.glyph, "shield")
check("single text", H.bar.text, "NL-AMS-001")
check("single colour", H.bar.color, "primary")
check("glyph colour follows", H.bar.glyphColor, "primary")
check("tooltip server", tooltip("tooltip.server"), "nl-ams-wg-001")
check("tooltip city from relay list", tooltip("tooltip.city"), "Amsterdam, Netherlands")
check("tooltip exit ip", tooltip("tooltip.exit_ip"), "193.2.2.1")
check("tooltip health", tooltip("tooltip.health"), "health.yes")
check("tooltip handshake", tooltip("tooltip.handshake"), "tooltip.seconds_ago n=12")
check("tooltip dns", tooltip("tooltip.dns"), "adguard")
check("tooltip failover", tooltip("tooltip.failover"), "on")
check("relay list read once", H.reads.log[RELAYS], 1)
check("reads within 4 in flight", H.reads.peak <= 4, true)
check("relay interval back to slow after parse", H.bar.intervals[#H.bar.intervals], 2000)
check("parse used a fast interval", table.find(H.bar.intervals, 60) ~= nil, true)

settle()
check("same stamp does not re-read relays", H.reads.log[RELAYS], 1)
f[STATUS] = kv({ "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=yes", "handshake_age=12", "mode=single", "relays_fetched=1796700000" })
settle()
check("new stamp re-reads relays", H.reads.log[RELAYS], 2)

-- Multihop label
f[STATUS] = kv({ "state=up", "name=nl-ams-wg-001", "label=IE>NL", "healthy=yes", "handshake_age=5", "mode=multihop", "entry=ie-dub-wg-001", "exit=nl-ams-wg-001", "relays_fetched=1796700000" })
settle()
check("multihop text", H.bar.text, "IE\u{2192}NL")
check("multihop tooltip server", tooltip("tooltip.server"), "ie-dub-wg-001 \u{2192} nl-ams-wg-001")

-- Waiting, down
f[STATUS] = kv({ "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=waiting", "handshake_age=-1", "mode=single", "relays_fetched=1796700000" })
settle()
check("waiting colour", H.bar.color, "secondary")
check("waiting glyph", H.bar.glyph, "shield-off")
check("no handshake tooltip", tooltip("tooltip.handshake"), "tooltip.no_handshake")
f[STATUS] = kv({ "state=down", "healthy=no", "handshake_age=-1", "relays_fetched=1796700000" })
settle()
check("down text", H.bar.text, "off")
check("down colour", H.bar.color, "error")
check("down glyph", H.bar.glyph, "shield-off")

-- Window overrides: leak and direct win, vpn shows the label
f[STATUS] = kv(UP)
f[WINDOW] = "focused=leak\nleaks=1\ndirect=0\nvpn=0\n"
settle()
check("leak text", H.bar.text, "OFF")
check("leak colour", H.bar.color, "error")
check("leak glyph", H.bar.glyph, "shield-off")
check("tooltip off vpn", tooltip("tooltip.off_vpn"), "1")
f[WINDOW] = "focused=direct\nleaks=0\ndirect=1\nvpn=0\n"
settle()
check("direct text", H.bar.text, "direct")
check("direct colour", H.bar.color, "secondary")
f[WINDOW] = "focused=vpn\nleaks=0\ndirect=0\nvpn=1\n"
settle()
check("vpn window text", H.bar.text, "NL-AMS-001")
check("vpn window colour", H.bar.color, "primary")

-- Click toggles the panel
onClick()
check("click toggles panel", H.toggled, "magnus/mullvad-netns:picker")

-- Scroll: no favourites cycles the namespace's own list
local ranBefore = #H.commands
onScroll("vertical", 1, true)
H.flush()
check("scroll next without favourites", H.commands[ranBefore + 1], B .. " cycle next")
onScroll("vertical", -1, true)
H.flush()
check("scroll prev without favourites", H.commands[ranBefore + 2], B .. " cycle prev")
onScroll("horizontal", 1, true)
onScroll("vertical", 1, false)
H.flush()
check("horizontal and mid-gesture scroll ignored", #H.commands, ranBefore + 2)

-- favourites.txt is not re-read every poll (m13)
check("favourites read once at start", H.reads.log[FAV] ~= nil, true)
local favReads = H.reads.log[FAV]
local function poll1() update(); H.flush() end
for _ = 1, 10 do poll1() end
check("no re-read within 30 s of polls", H.reads.log[FAV], favReads)
for _ = 1, 8 do poll1() end
check("re-read after 30 s of polls", H.reads.log[FAV], favReads + 1)
check("reads still within 4 in flight", H.reads.peak <= 4, true)

-- Scroll with favourite servers: next/prev through them, wrapping
f[FAV] = "city:se-sto\nserver:nl-ams-wg-001\nserver:ie-dub-wg-002\nbogus\nserver:se-sto-wg-001\n"
local beforeClick = H.reads.log[FAV]
for _ = 1, 3 do poll1() end
check("changed file not re-read without signal", H.reads.log[FAV], beforeClick)
onClick() -- panel toggled: favourites may have changed
poll1()
poll1()
check("re-read after panel toggle", H.reads.log[FAV], beforeClick + 1)
onScroll("vertical", 1, true)
H.flush()
check("scroll next favourite", H.lastCommand(), B .. " use ie-dub-wg-002")
f[STATUS] = kv({ "state=up", "name=se-sto-wg-001", "label=SE-STO-001", "healthy=yes", "handshake_age=1", "mode=single", "relays_fetched=1796700000" })
settle()
onScroll("vertical", 1, true)
H.flush()
check("scroll wraps to first favourite", H.lastCommand(), B .. " use nl-ams-wg-001")
onScroll("vertical", -1, true)
H.flush()
check("scroll prev favourite", H.lastCommand(), B .. " use ie-dub-wg-002")

-- Failure notifies; a second scroll while one runs is ignored
H.respond = function() return { exitCode = 1, stdout = "", stderr = "denied\nmore", timedOut = false } end
onScroll("vertical", 1, true)
local n = #H.commands
onScroll("vertical", 1, true)
check("scroll ignored while switching", #H.commands, n)
H.flush()
check("scroll failure notifies", H.errors[#H.errors] and H.errors[#H.errors].body, "denied")
H.respond = function() return { exitCode = 0, stdout = "", stderr = "" } end

-- Refusal fallback: reads go direct and the widget still paints
H.refuseReads = true
f[STATUS] = kv({ "state=up", "name=ie-dub-wg-001", "label=IE-DUB-001", "healthy=yes", "handshake_age=2", "mode=single", "relays_fetched=1796700000" })
settle()
check("refused reads still paint", H.bar.text, "IE-DUB-001")
H.refuseReads = false

-- Every command went through commandFor
local allowed = true
for _, cmd in ipairs(H.commands) do
  local words = {}
  for w in string.gmatch(cmd, "%S+") do table.insert(words, w) end
  local args = {}
  for i = 5, #words do table.insert(args, words[i]) end
  if table.concat(words, " ", 1, 3) ~= B or __relays.commandFor(words[4], args) ~= cmd then allowed = false end
end
check("widget commands all from commandFor", allowed, true)

-- Real-size relay list: the relay read callback parses nothing; ticks parse a bounded number of rows.
do
  local maxStep, beginRows, steps = 0, 0, 0
  local origBegin, origStep = __relays.beginParse, __relays.stepParse
  __relays.beginParse = function(text)
    local job = origBegin(text)
    beginRows = math.max(beginRows, #job.result.relays)
    return job
  end
  __relays.stepParse = function(job, n)
    local done = origStep(job, n)
    maxStep = math.max(maxStep, job.rows)
    steps += 1
    return done
  end
  f[RELAYS] = RELAYS_FULL_TSV
  f[STATUS] = kv({ "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=yes", "handshake_age=12", "mode=single",
    "exit_ip=193.2.2.1", "dns_mode=adguard", "failover=on", "relays_fetched=1796800000" })
  for _ = 1, 80 do tick() end
  check("full list: parsed", __relays.beginParse ~= nil and steps >= 1, true)
  check("full list: begin parses no rows in the read callback", beginRows, 0)
  check("full list: step bounded", maxStep <= PARSE_ROWS and maxStep > 0, true)
  check("full list: spread over steps", steps >= math.ceil(558 / PARSE_ROWS), true)
  check("full list: hostname lookup", byHost["se-sto-wg-001"] ~= nil, true)
  __relays.beginParse, __relays.stepParse = origBegin, origStep
end

print(("%d checks, %d failed"):format(count, failures))
if failures > 0 then error("widget tests failed") end
