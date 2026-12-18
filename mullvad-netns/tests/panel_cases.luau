-- Panel behaviour tests; run through tests/panel_test.sh.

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
local SETTINGS = "/var/lib/mullvad-netns/settings"
local FAV = "/srv/data/favourites.txt"
local RECENT = "/srv/data/recents.txt"

local function statusText(fields)
  local out = {}
  for _, kv in ipairs(fields) do table.insert(out, kv .. "\n") end
  return table.concat(out)
end
local UP = { "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=yes", "handshake_age=12", "mode=single",
  "country=nl", "city=ams", "exit_ip=193.2.2.1", "dns_mode=adguard", "failover=off", "relays_fetched=1796600000" }
local DOWN = { "state=down", "healthy=no", "handshake_age=-1", "relays_fetched=1796600000" }

f[STATUS] = statusText(UP)
f[SETTINGS] = "dns=adguard\nfailover=off\nfailover_scope=city\n"
f["/var/lib/mullvad-netns/relays.tsv"] = RELAYS_TSV
f[FAV] = "server:nl-ams-wg-002\ncity:se-sto\nbogus line\n"
f[RECENT] = "ie-dub-wg-001\nse-sto\n"
H.settings["shell.show_close_buttons"] = true

local function reopen(context)
  onOpen(context)
  H.flush()
end

local function expandNl()
  if H.byKey("toggle-country-nl") and not H.byKey("city-nl-ams") then H.clickKey("toggle-country-nl") end
  if not H.byKey("srv-nl-ams-wg-001") then H.clickKey("toggle-city-nl-ams") end
end

-- Open: status up, relay list parsed in follow-up ticks, nothing pinged or run
reopen(nil)
check("header shows server label", H.labelContaining("NL-AMS-001") ~= nil, true)
check("header shows place", H.labelContaining("Amsterdam, Netherlands") ~= nil, true)
check("header shows exit ip", H.labelContaining("card.exit_ip ip=193.2.2.1") ~= nil, true)
check("header health", H.labelContaining("health.yes") ~= nil, true)
check("header handshake", H.labelContaining("card.handshake age=age.seconds n=12") ~= nil, true)
check("up: disconnect button", H.byKey("cmd-down") ~= nil, true)
check("up: no connect button", H.byKey("cmd-up"), nil)
check("country rows after parse", H.byKey("country-nl") ~= nil, true)
check("opening runs no command", #H.commands, 0)
check("reads never exceed 4 in flight", H.reads.peak <= 4, true)
check("close button shown", H.find(function(n) return n.kind == "button" and n.props.glyph == "x" and n.props.tooltip == "actions.close" end) ~= nil, true)
check("opaque background by default", H.tree().props.fill, "surface")
check("persisted favourite shown filled", (function()
  expandNl()
  local b = H.byKey("star-srv-nl-ams-wg-002")
  return b and b.props.glyph
end)(), "star-filled")
check("favourite from file only valid lines", f[FAV], "server:nl-ams-wg-002\ncity:se-sto\nbogus line\n")

-- Connect server -> exact argv, recent after connect
H.click(H.byKey("cmd-srv-nl-ams-wg-004"))
check("connect server argv", H.lastCommand(), B .. " use nl-ams-wg-004")
check("recent persisted after connect", f[RECENT], "nl-ams-wg-004\nie-dub-wg-001\nse-sto\n")
check("success message", H.labelContaining("msg.connected name=nl-ams-wg-004") ~= nil, true)
check("status re-read after command", H.reads.log[STATUS] >= 2, true)

-- Connect city / country -> use-location
H.click(H.byKey("cmd-loc-nl-ams"))
check("connect city argv", H.lastCommand(), B .. " use-location nl-ams")
H.click(H.byKey("cmd-loc-nl"))
check("connect country argv", H.lastCommand(), B .. " use-location nl")
check("recent city then country", string.sub(f[RECENT], 1, 15), "nl\nnl-ams\nnl-am")
check("recents capped at 5", select(2, string.gsub(f[RECENT], "\n", "")) <= 5, true)

-- Stars persist; rows do not move
local before = H.childKeys("tree")
H.clickKey("star-srv-nl-ams-wg-001")
H.clickKey("star-city-nl-ams")
H.clickKey("star-country-nl")
check("star writes favourites", f[FAV], "server:nl-ams-wg-002\ncity:se-sto\nserver:nl-ams-wg-001\ncity:nl-ams\ncountry:nl\n")
check("rows stable after starring", H.childKeys("tree"), before)
H.clickKey("star-srv-nl-ams-wg-001")
check("unstar removes", string.find(f[FAV], "server:nl-ams-wg-001", 1, true), nil)
check("rows stable after unstarring", H.childKeys("tree"), before)

-- Search, including collapsed groups
H.clickKey("toggle-country-nl") -- collapse nl
check("nl collapsed hides cities", H.byKey("city-nl-ams"), nil)
H.change("search", "stockh")
check("search shows matching country", H.byKey("country-se") ~= nil, true)
check("search hides others", H.byKey("country-nl"), nil)
check("search opens collapsed group", H.byKey("city-se-sto") ~= nil, true)
check("search shows servers", H.byKey("srv-se-sto-wg-001") ~= nil, true)
H.change("search", "ie-cor-wg-002")
check("search by hostname", H.byKey("srv-ie-cor-wg-002") ~= nil, true)
check("hostname search hides siblings", H.byKey("srv-ie-cor-wg-001"), nil)
H.change("search", "zzzz")
check("no match label", H.labelContaining("no_match") ~= nil, true)
H.change("search", "")
check("tree back after clearing", H.byKey("country-nl") ~= nil, true)
check("expand state kept across renders", H.byKey("city-nl-ams"), nil)
H.clickKey("toggle-country-nl")
check("inactive hidden by default", H.byKey("srv-nl-ams-wg-005"), nil)
H.find(function(n) return n.props.key == "filter-inactive-toggle" end).props.onChange("true")
H.flush()
check("show inactive reveals relay", H.byKey("srv-nl-ams-wg-005") ~= nil, true)
check("inactive relay cannot connect", H.byKey("cmd-srv-nl-ams-wg-005").props.enabled, false)
H.byKey("filter-inactive-toggle").props.onChange("false")
H.flush()
H.byKey("filter-owned-toggle").props.onChange("true")
H.flush()
check("owned only hides rented", H.byKey("srv-nl-ams-wg-004"), nil)
check("owned only keeps owned", H.byKey("srv-nl-ams-wg-001") ~= nil, true)
H.byKey("filter-owned-toggle").props.onChange("false")
H.flush()
local providerSelect = H.byKey("filter-provider")
providerSelect.props.onChange("0", "Blix")
H.flush()
H.flush()
check("provider filter", H.byKey("country-ie"), nil)
H.byKey("filter-provider").props.onChange("0", "filters.all_providers")
H.flush()
check("provider cleared", H.byKey("country-ie") ~= nil, true)
check("current server highlighted", H.byKey("cmd-srv-nl-ams-wg-001").props.variant, "primary")

-- Latency: on demand, argv uses the relay ip, at most 4 at once, cached
H.respond = function(argv)
  if argv[1] == "ping" then
    local last = tonumber(string.match(argv[5], "(%d+)$")) or 0
    return { exitCode = 0, stdout = ("64 bytes from %s: icmp_seq=1 ttl=60 time=%d.4 ms\n"):format(argv[5], 10 + last * 5), stderr = "" }
  end
  return { exitCode = 0, stdout = "", stderr = "" }
end
local pingBefore = #H.commands
H.byKey("measure-nl-ams").props.onClick()
local issued = {}
for i = pingBefore + 1, #H.commands do table.insert(issued, H.commands[i]) end
check("four pings start at once", #issued, 4)
check("ping argv", issued[1], "ping -c1 -W1 -n 193.2.2.1")
H.flush()
check("all active relays pinged", #H.commands - pingBefore, 6)
check("never more than 4 concurrent", H.pings.peak <= 4 and H.pings.peak >= 1, true)
check("inactive relay not pinged", string.find(table.concat(H.commands, "|"), "193.2.2.5", 1, true), nil)
check("latency shown", H.labelContaining("latency.ms ms=15") ~= nil, true)
check("measure leaves rows in place", H.byKey("srv-nl-ams-wg-001") ~= nil, true)
local cmdCount = #H.commands
H.click(H.byKey("fastest-nl-ams"))
check("fastest uses cached latency", H.lastCommand(), B .. " use nl-ams-wg-001")
H.respond = function() return { exitCode = 0, stdout = "", stderr = "" } end

-- Header buttons
H.click(H.byKey("cmd-reconnect"))
check("reconnect argv", H.lastCommand(), B .. " reconnect")
H.click(H.byKey("cmd-down"))
check("disconnect argv", H.lastCommand(), B .. " down")
f[STATUS] = statusText(DOWN)
reopen(nil)
check("down: connect button", H.byKey("cmd-up") ~= nil, true)
check("down: reconnect disabled", H.byKey("cmd-reconnect").props.enabled, false)
check("down: not connected label", H.labelContaining("card.not_connected") ~= nil, true)
check("down: health bad", H.labelContaining("health.no") ~= nil, true)
H.click(H.byKey("cmd-up"))
check("connect argv", H.lastCommand(), B .. " up")
f[STATUS] = statusText({ "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=waiting", "handshake_age=-1", "mode=single" })
reopen(nil)
check("waiting health", H.labelContaining("health.waiting") ~= nil, true)
check("no handshake text", H.labelContaining("card.no_handshake") ~= nil, true)
f[STATUS] = statusText(UP)
reopen(nil)

-- Check button shows output in diagnostics
local lines = {}
for i = 1, 100 do table.insert(lines, "line " .. i) end
H.respond = function(argv)
  if argv[#argv] == "check" then return { exitCode = 0, stdout = table.concat(lines, "\n") .. "\n", stderr = "" } end
  return { exitCode = 0, stdout = "", stderr = "" }
end
H.click(H.byKey("cmd-check"))
check("check argv", H.lastCommand(), B .. " check")
local diagText = H.byKey("diag-text")
check("check opens diagnostics view", H.byKey("diag-card") ~= nil, true)
check("check message is fixed text", H.labelContaining("msg.check_ok") ~= nil, true)
check("diagnostics shown", diagText ~= nil, true)
local shown = select(2, string.gsub(diagText.props.text, "\n", "\n")) + 1
check("diagnostics truncated to 60 lines + note", shown, 61)
check("diagnostics monospace", diagText.props.fontFamily, "monospace")
H.respond = function() return { exitCode = 0, stdout = "", stderr = "" } end

-- Settings: DNS
H.click(H.byKey("dns-mullvad"))
check("dns mullvad argv", H.lastCommand(), B .. " set dns mullvad")
H.click(H.byKey("dns-adguard"))
check("dns adguard argv", H.lastCommand(), B .. " set dns adguard")
H.clickKey("dns-block")
check("apply disabled with no flags", H.byKey("cmd-dns-apply").props.enabled, false)
H.byKey("dnsflag-ads-toggle").props.onChange("true")
H.byKey("dnsflag-trackers-toggle").props.onChange("true")
H.byKey("dnsflag-social-toggle").props.onChange("true")
H.byKey("dnsflag-trackers-toggle").props.onChange("false")
H.click(H.byKey("cmd-dns-apply"))
check("dns flags argv", H.lastCommand(), B .. " set dns block:33")
f[SETTINGS] = "dns=block:5\nfailover=on\nfailover_scope=country\n"
reopen("settings")
check("block flags restored from settings", H.byKey("dnsflag-malware-toggle").props.checked, true)
check("block flags ads restored", H.byKey("dnsflag-ads-toggle").props.checked, true)
check("block flags trackers off", H.byKey("dnsflag-trackers-toggle").props.checked, false)

-- Failover
check("failover toggle reflects file", H.byKey("failover-toggle").props.checked, true)
H.byKey("failover-toggle").props.onChange("false")
H.flush()
check("failover off argv", H.lastCommand(), B .. " set failover off")
H.byKey("failover-toggle").props.onChange("true")
H.flush()
check("failover on argv", H.lastCommand(), B .. " set failover on")
H.click(H.byKey("scope-city"))
check("scope city argv", H.lastCommand(), B .. " set failover-scope city")
H.click(H.byKey("scope-country"))
check("scope country argv", H.lastCommand(), B .. " set failover-scope country")

-- Multihop
check("multihop disabled without entry", H.byKey("cmd-multihop").props.enabled, false)
H.change("entry-search", "dublin")
H.clickKey("entry-pick-ie-dub-wg-001")
check("multihop to current exit", (function() H.click(H.byKey("cmd-multihop")); return H.lastCommand() end)(), B .. " multihop ie-dub-wg-001 nl-ams-wg-001")
H.change("exit-search", "stockholm")
H.clickKey("exit-pick-se-sto-wg-002")
H.click(H.byKey("cmd-multihop"))
check("multihop chosen exit", H.lastCommand(), B .. " multihop ie-dub-wg-001 se-sto-wg-002")
check("multihop recorded as recent", string.sub(f[RECENT], 1, 14), "se-sto-wg-002\n")
H.change("exit-search", "dub")
H.clickKey("exit-pick-ie-dub-wg-001")
check("same entry and exit refused", H.byKey("cmd-multihop").props.enabled, false)
f[STATUS] = statusText({ "state=up", "name=se-sto-wg-002", "label=IE>SE", "healthy=yes", "handshake_age=3", "mode=multihop", "entry=ie-dub-wg-001", "exit=se-sto-wg-002" })
reopen("settings")
check("multihop header", H.labelContaining("card.multihop entry=ie-dub-wg-001 exit=se-sto-wg-002") ~= nil, true)
H.click(H.byKey("cmd-single"))
check("back to single hop argv", H.lastCommand(), B .. " use se-sto-wg-002")
f[STATUS] = statusText(UP)

-- Relay list age and refresh
check("relay list age shown", H.labelContaining("settings.relay_age") ~= nil, true)
local fetchedReads = H.reads.log["/var/lib/mullvad-netns/relays.tsv"]
H.click(H.byKey("cmd-relays-refresh"))
check("refresh argv", H.lastCommand(), B .. " relays-refresh")
check("relay list re-read after refresh", H.reads.log["/var/lib/mullvad-netns/relays.tsv"] > fetchedReads, true)

-- Favourites view
reopen("favourites")
check("favourite server row", H.byKey("srv-nl-ams-wg-002") ~= nil, true)
check("favourite city row", H.byKey("fav-city:se-sto") ~= nil, true)
check("recent rows", H.byKey("recent-se-sto-wg-002") ~= nil, true)
H.click(H.byKey("cmd-loc-se-sto"))
check("favourite city connect", H.lastCommand(), B .. " use-location se-sto")
H.click(H.byKey("cmd-recent-se-sto-wg-002"))
check("recent connect", H.lastCommand(), B .. " use se-sto-wg-002")
local pc = #H.commands
H.byKey("measure-favourites").props.onClick()
H.flush()
check("measure favourites pings the starred server", H.commands[pc + 1], "ping -c1 -W1 -n 193.2.2.2")
check("favourites ping only favourite servers", #H.commands - pc, 1)

-- Un-starring keeps rows in place as "removed - undo" until the view changes (m13)
H.click(H.byKey("star-fav-city:se-sto"))
check("unstar writes file without the city", string.find(f[FAV], "city:se-sto", 1, true), nil)
check("removed row keeps its slot", H.byKey("fav-city:se-sto") ~= nil, true)
check("removed row offers undo", H.byKey("undo-fav-city:se-sto") ~= nil, true)
check("rows below do not shift", H.byKey("srv-nl-ams-wg-002") ~= nil, true)
H.click(H.byKey("undo-fav-city:se-sto"))
check("undo restores the favourite", string.find(f[FAV], "city:se-sto", 1, true) ~= nil, true)
check("undo shows the normal row", H.byKey("undo-fav-city:se-sto"), nil)
H.click(H.byKey("star-fav-city:se-sto"))
H.clickKey("tab-locations")
H.clickKey("tab-favourites")
check("removed row dropped after view change", H.byKey("fav-city:se-sto"), nil)
H.click(H.byKey("star-srv-nl-ams-wg-002"))
check("other row also removable", H.byKey("undo-fav-server:nl-ams-wg-002") ~= nil, true)
H.click(H.byKey("undo-fav-server:nl-ams-wg-002"))

-- Failure path: notifyError with stderr's first line, nothing recorded, state consistent
H.respond = function() return { exitCode = 2, stdout = "", stderr = "no such relay\nsecond line", timedOut = false } end
local recentsBefore = f[RECENT]
local statusReads = H.reads.log[STATUS]
reopen("locations")
expandNl()
H.click(H.byKey("cmd-srv-nl-ams-wg-006"))
check("failure notifies", H.errors[#H.errors] and H.errors[#H.errors].body, "no such relay")
check("failure message shown", H.labelContaining("no such relay") ~= nil, true)
check("failure does not touch recents", f[RECENT], recentsBefore)
check("failure leaves button usable", H.byKey("cmd-srv-nl-ams-wg-006").props.enabled, true)
check("failure re-reads status", H.reads.log[STATUS] > statusReads, true)
H.respond = function() return { exitCode = 0, stdout = "", stderr = "" } end

-- readFileAsync refused: falls back to direct reads
H.refuseReads = true
reopen("locations")
check("refused async reads still render tree", H.byKey("country-nl") ~= nil, true)
check("refused async reads still show header", H.labelContaining("NL-AMS-001") ~= nil, true)
H.refuseReads = false

-- A spacer grows by default and squeezes the labels beside it (server names were
-- cut to "IE-DUB-WG-..." in the clicked panel); fixed indents must say flexGrow = 0.
reopen("locations")
expandNl()
check("tree has an expanded server row", H.byKey("srv-nl-ams-wg-001") ~= nil, true)
check("every spacer has flexGrow = 0", H.find(function(n) return n.kind == "spacer" and n.props.flexGrow ~= 0 end), nil)

-- The status line reserves its row, so the first message cannot shift the list under the pointer.
reopen("locations")
check("status line present while idle", H.byKey("message") ~= nil, true)
check("status line blank while idle", H.byKey("message").props.text, "\u{a0}")

-- Config and settings variants
H.settings["shell.show_close_buttons"] = false
H.config.opaque_background = false
reopen(nil)
check("no close button when disabled", H.find(function(n) return n.kind == "button" and n.props.glyph == "x" and n.props.tooltip == "actions.close" end), nil)
check("transparent when opaque off", H.tree().props.fill, nil)

-- Nothing the panel ran may differ from what commandFor allows
local allowed = true
local offender = ""
for _, cmd in ipairs(H.commands) do
  if string.sub(cmd, 1, 5) ~= "ping " then
    local words = {}
    for w in string.gmatch(cmd, "%S+") do table.insert(words, w) end
    local prefix = table.concat(words, " ", 1, 3)
    local args = {}
    for i = 5, #words do table.insert(args, words[i]) end
    if prefix ~= B or __relays.commandFor(words[4], args) ~= cmd then allowed = false offender = cmd end
  end
end
check("every command came from commandFor (" .. offender .. ")", allowed, true)
check("reads stayed within 4 in flight", H.reads.peak <= 4, true)

-- Real-size relay list (558 rows): the host kills a callback that exceeds its CPU
-- budget, so no callback may do O(file) work. Parse and tree build run in bounded steps.
do
  local rows = 558
  local maxParse, maxTree, beginRows, firstRows = 0, 0, 0, nil
  local origBegin, origStep, origTreeStep = __relays.beginParse, __relays.stepParse, __relays.stepTree
  __relays.beginParse = function(text)
    local job = origBegin(text)
    beginRows = math.max(beginRows, #job.result.relays)
    return job
  end
  __relays.stepParse = function(job, n)
    local done = origStep(job, n)
    maxParse = math.max(maxParse, job.rows)
    return done
  end
  local treeSteps = 0
  __relays.stepTree = function(job, n)
    local before = job.index
    local done = origTreeStep(job, n)
    maxTree = math.max(maxTree, job.index - before)
    treeSteps += 1
    return done
  end
  f["/var/lib/mullvad-netns/relays.tsv"] = RELAYS_FULL_TSV
  f[STATUS] = statusText({ "state=up", "name=nl-ams-wg-001", "label=NL-AMS-001", "healthy=yes", "handshake_age=12",
    "mode=single", "country=nl", "city=ams", "exit_ip=193.2.2.1", "dns_mode=adguard", "failover=off", "relays_fetched=1796700000" })
  panel.close()
  local ticks0 = H.ticks()
  reopen("locations")
  check("full list: parsed", #relays >= 540, true)
  check("full list: tree shown", H.byKey("country-nl") ~= nil, true)
  check("full list: begin parses no rows in the read callback", beginRows, 0)
  check("full list: parse step bounded", maxParse <= PARSE_ROWS and maxParse > 0, true)
  check("full list: tree step bounded", maxTree <= TREE_ROWS and maxTree > 0, true)
  check("full list: parse spread over ticks", H.ticks() - ticks0 >= math.ceil(rows / PARSE_ROWS), true)
  check("full list: tree spread over steps", treeSteps >= math.ceil(rows / TREE_ROWS), true)
  check("full list: lookup tables built", byHost["nl-ams-wg-004"] ~= nil and cityNames["nl-ams"] ~= nil and countryNames["nl"] ~= nil, true)
  check("full list: providers", #providers > 3, true)
  -- A filter change restarts the bounded tree build; the old tree stays until the new one is ready.
  local treeBefore = treeSteps
  H.change("search", "dublin")
  check("full list: search rebuilt in steps", treeSteps - treeBefore >= math.ceil(rows / TREE_ROWS), true)
  check("full list: search result", H.byKey("country-ie") ~= nil and H.byKey("country-nl") == nil, true)
  H.change("search", "")
  check("full list: tree back", H.byKey("country-nl") ~= nil, true)
  __relays.beginParse, __relays.stepParse, __relays.stepTree = origBegin, origStep, origTreeStep
end

-- The connected location is pinned to the top of the tree when the panel opens,
-- and stays put while the panel is open (rows must not move under the pointer).
do
  local function firstCountry() return (string.split(H.childKeys("tree"), ",")[1]) end
  local function up(cc, city, host)
    f[STATUS] = statusText({ "state=up", "name=" .. host, "label=X", "healthy=yes", "handshake_age=12",
      "mode=single", "country=" .. cc, "city=" .. city, "exit_ip=193.2.2.1", "dns_mode=adguard", "failover=off",
      "relays_fetched=1796700000" })
  end
  up("se", "sto", "se-sto-wg-001")
  panel.close()
  reopen("locations")
  check("pin: connected country first", firstCountry(), "country-se")
  up("ie", "dub", "ie-dub-wg-001")
  H.clickKey("cmd-reconnect")
  H.flush()
  check("pin: order unchanged while open", firstCountry(), "country-se")
  panel.close()
  reopen("locations")
  check("pin: new country first after reopen", firstCountry(), "country-ie")
  f[STATUS] = statusText({ "state=down", "name=none", "relays_fetched=1796700000" })
  panel.close()
  reopen("locations")
  check("pin: tree in normal order when down", firstCountry(), "country-al")
  up("nl", "ams", "nl-ams-wg-001")
  panel.close()
  reopen("locations")
end

-- A reload (after any action) must not restart a parse in progress for the same relays_fetched stamp.
do
  local begins, fired = 0, false
  local oB, oS = __relays.beginParse, __relays.stepParse
  __relays.beginParse = function(text) begins += 1; return oB(text) end
  __relays.stepParse = function(job, n)
    if not fired then
      fired = true
      local b = H.byKey("cmd-down") or H.byKey("cmd-up")
      if b then b.props.onClick() end
    end
    return oS(job, n)
  end
  f["/var/lib/mullvad-netns/relays.tsv"] = RELAYS_FULL_TSV
  panel.close()
  reopen("locations")
  check("m5: action during parse fired", fired, true)
  check("m5: parse not restarted by reload", begins, 1)
  __relays.beginParse, __relays.stepParse = oB, oS
end

print(("%d checks, %d failed"):format(count, failures))
if failures > 0 then error("panel tests failed") end
