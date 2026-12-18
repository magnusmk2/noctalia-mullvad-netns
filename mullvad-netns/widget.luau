-- Bar widget: shield glyph, colour and short server label for the Mullvad
-- namespace. Files are read asynchronously; the relay list is read only when
-- the status file reports a different `relays_fetched`, and parsed a few rows
-- per tick so no callback exceeds its CPU budget.

local R = require("./relays.luau")

local PANEL_ID = "magnus/mullvad-netns:picker"
local STATUS_PATH = "/run/mullvad-netns/status"
local RELAYS_PATH = "/var/lib/mullvad-netns/relays.tsv"
local SLOW_MS = 2000
local FAST_MS = 60
-- A script callback has a tiny CPU budget (about 0.2 ms), so a few rows are parsed per tick.
local PARSE_ROWS = 20

local status = R.parseStatus(nil)
local window = R.parseWindow(nil)
local favouriteHosts = {}
local FAV_REREAD_POLLS = 15 -- x SLOW_MS = 30 s
local favPolls = nil
local favStale = false
local byHost = {}
local relaysTried = false
local triedStamp = nil
local relayLoading = false
local parseJob = nil
local inFlight = 0
local stalled = 0
local switching = false
local dataDir = nil

local function tr(key, subst) return noctalia.tr(key, subst) end

local function windowPath()
  local runtime = noctalia.getenv("XDG_RUNTIME_DIR") or ""
  if runtime == "" then return nil end
  return runtime .. "/mullvad-window"
end

local function placeText()
  local relay = byHost[status.exit or status.name or ""]
  if relay then return relay.city .. ", " .. relay.country end
  local parts = {}
  if status.city and status.city ~= "" then table.insert(parts, status.city) end
  if status.country and status.country ~= "" then table.insert(parts, status.country) end
  return table.concat(parts, ", ")
end

local function paint()
  local label = R.shortLabel(status, byHost)
  local view = R.healthView(status, window, label)
  barWidget.setGlyph(view.glyph)
  barWidget.setText(view.text)
  barWidget.setColor(view.color, "script")
  barWidget.setGlyphColor(view.color, "script")

  local healthKey = if status.healthy == "yes" then "yes" elseif status.healthy == "waiting" then "waiting" else "no"
  local handshake = if status.handshake_age < 0 then tr("tooltip.no_handshake") else tr("tooltip.seconds_ago", { n = status.handshake_age })
  local server = status.name or tr("tooltip.none")
  if status.mode == "multihop" then server = (status.entry or "?") .. " \u{2192} " .. (status.exit or status.name or "?") end
  local rows = {
    { key = tr("tooltip.server"), value = server },
    { key = tr("tooltip.city"), value = placeText() ~= "" and placeText() or tr("tooltip.none") },
    { key = tr("tooltip.exit_ip"), value = status.exit_ip or tr("tooltip.none") },
    { key = tr("tooltip.health"), value = tr("health." .. healthKey) .. (status.reason and (" (" .. status.reason .. ")") or "") },
    { key = tr("tooltip.handshake"), value = handshake },
    { key = tr("tooltip.dns"), value = status.dns_mode or tr("tooltip.none") },
    { key = tr("tooltip.failover"), value = (status.failover or "off") .. ((status.failover_note and status.failover_note ~= "") and (" - " .. status.failover_note) or "") },
    { key = tr("tooltip.focused"), value = window.focused },
    { key = tr("tooltip.on_vpn"), value = window.vpn },
    { key = tr("tooltip.off_vpn"), value = window.leaks },
    { key = tr("tooltip.click"), value = tr("tooltip.click_hint") },
    { key = tr("tooltip.scroll"), value = tr("tooltip.scroll_hint") },
  }
  barWidget.setTooltip(rows)
end

local function finishParse()
  local job = parseJob
  parseJob = nil
  relayLoading = false
  noctalia.setUpdateInterval(SLOW_MS)
  if job == nil or job.result.error ~= nil then return end
  byHost = job.byHost
  paint()
end

local function read(path, onResult)
  inFlight += 1
  local function complete(contents)
    inFlight -= 1
    onResult(contents)
  end
  if not noctalia.readFileAsync(path, complete) then
    complete((noctalia.readFile(path)))
  end
end

local function beginRelayRead()
  if relayLoading then return end
  relayLoading = true
  read(RELAYS_PATH, function(contents)
    parseJob = R.beginParse(contents)
    if parseJob.done then
      finishParse()
    else
      noctalia.setUpdateInterval(FAST_MS)
    end
  end)
end

local function poll()
  if inFlight > 0 then
    stalled += 1
    if stalled < 5 then return end
    inFlight, stalled = 0, 0 -- a lost callback must not freeze the widget
  end
  stalled = 0
  read(STATUS_PATH, function(contents)
    status = R.parseStatus(contents)
    if not relayLoading and (not relaysTried or (status.relays_fetched ~= nil and status.relays_fetched ~= triedStamp)) then
      relaysTried = true
      triedStamp = status.relays_fetched
      beginRelayRead()
    end
    paint()
  end)
  if favPolls ~= nil then favPolls += 1 end
  local wp = windowPath()
  if wp ~= nil then
    read(wp, function(contents)
      window = R.parseWindow(contents)
      paint()
    end)
  end
  -- favourites.txt: once at start, after the panel was toggled, then at most every
  -- FAV_REREAD_POLLS (no cross-script change signal exists). Own reads stay <= 4 in flight.
  if dataDir ~= nil and (favPolls == nil or favStale or favPolls >= FAV_REREAD_POLLS) then
    favPolls, favStale = 0, false
    read(dataDir .. "/favourites.txt", function(contents)
      favouriteHosts = R.serversOf(R.deserializeFavourites(contents))
    end)
  end
end

function update()
  if parseJob ~= nil then
    if R.stepParse(parseJob, PARSE_ROWS) then finishParse() end
    return
  end
  poll()
end

function onClick()
  favStale = true -- the panel may change favourites; re-read on the next poll
  noctalia.togglePanel(PANEL_ID)
end

local function fail(detail)
  noctalia.notifyError(tr("error.title"), detail)
end

function onScroll(axis, steps, startsGesture)
  if axis ~= "vertical" or not startsGesture or switching or steps == 0 then return end
  local dir = if steps > 0 then "next" else "prev"
  local target = R.cycleHost(favouriteHosts, status.exit or status.name, dir)
  local argv
  if target ~= nil then argv = R.argvFor("use", { target }) else argv = R.argvFor("cycle", { dir }) end
  if argv == nil then return end
  switching = true
  local accepted = noctalia.runAsync(argv, function(result)
    switching = false
    if result.exitCode ~= 0 then
      local detail = R.firstLine(result.stderr)
      fail(detail ~= "" and detail or tr("error.exit_code", { code = result.exitCode }))
    end
    poll()
  end, 30000)
  if not accepted then
    switching = false
    fail(tr("error.not_started"))
  end
end

dataDir = (noctalia.pluginDataDir())
noctalia.setUpdateInterval(SLOW_MS)
paint()
poll()
