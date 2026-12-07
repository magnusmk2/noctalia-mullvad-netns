-- Mullvad namespace panel: header card, Locations tree, Favourites and Settings.
-- Every backend command comes from relays.luau (commandFor/argvFor); the panel
-- never builds a command from other text.

local R = require("./relays.luau")

local STATUS_PATH = "/run/mullvad-netns/status"
local SETTINGS_PATH = "/var/lib/mullvad-netns/settings"
local RELAYS_PATH = "/var/lib/mullvad-netns/relays.tsv"

local VIEWS = { "locations", "favourites", "settings" }
-- A host callback has a tiny CPU budget (about 0.2 ms of work), so relay parsing and
-- the tree filter run a few rows per frame tick; nothing here is O(file) per callback.
local PARSE_ROWS = 20 -- relay rows parsed per frame tick
local TREE_ROWS = 60 -- relays filtered into the tree per frame tick
local MAX_PING = 4
local MAX_PICK = 6
local AUTO_EXPAND_LIMIT = 60 -- with a search, cities open by themselves up to this many servers
local DNS_FLAGS = {
  { "ads", 1 }, { "trackers", 2 }, { "malware", 4 }, { "adult", 8 }, { "gambling", 16 }, { "social", 32 },
}

local function tr(key, subst) return noctalia.tr(key, subst) end

-- UI state
local view = "locations"
local query = ""
local ownedOnly = false
local showInactive = false
local provider = ""
local expandedCountry = {} -- cc -> bool (nil: default)
local expandedCity = {} -- "cc-code" -> bool
local message = nil -- { text, error }
local diag = ""
local radiusScale = 1
local closeButton = true
local opaque = true

-- Data
local status = R.parseStatus(nil)
-- Connected location pinned to the top of the tree. Taken once per panel open so
-- rows never jump under the pointer when you connect from them.
local pinCc, pinCity = nil, nil
local pinPending = true
local settings = {}
local relays = {}
local byHost = {}
local cityNames = {}
local countryNames = {}
local providers = {}
local cityRelays = {}
local relayFetched = nil
local relayError = nil
local parseJob = nil
local parseStamp = nil -- relays_fetched seen when the running parse was started
local treeJob = nil -- incremental tree build for treeSig
local treeSig = nil
local treeCountries = nil -- last finished tree (may be stale while a new one builds)
local treeBase = nil -- the same tree before pinning, in natural order
local relayGen = 0
local favourites = {}
local recents = {}
local dataDir = nil
local dataWarned = false
local latency = {}
local pingFailed = {}
local pingQueue = {}
local pingActive = 0
local pingPending = {}
local cityPinging = {}
local busy = {}
local generation = 0
local loadedOnce = false

-- Settings view drafts
local dnsBlockMode = false
local dnsFlags = 0
local entryHost = nil
local exitHost = nil
local entryQuery = ""
local exitQuery = ""

local render

local function now() return os.time() end

-- ── Reading ──────────────────────────────────────────────────────────────────

-- At most 4 requests in flight (the host's limit); a refused request falls back
-- to a direct read of the (small) file. onEach(index, contents), then onDone().
local function readFiles(paths, onEach, onDone, isCurrent)
  local nextIndex, inFlight, finished = 1, 0, false
  local pump
  local function complete(index, contents)
    inFlight -= 1
    if not isCurrent() then return end
    onEach(index, contents)
    pump()
  end
  pump = function()
    while inFlight < 4 and nextIndex <= #paths do
      local index = nextIndex
      nextIndex += 1
      inFlight += 1
      if not noctalia.readFileAsync(paths[index], function(contents) complete(index, contents) end) then
        complete(index, (noctalia.readFile(paths[index])))
      end
    end
    if inFlight == 0 and nextIndex > #paths and not finished then
      finished = true
      if isCurrent() then onDone() end
    end
  end
  pump()
end

local function updateTick()
  panel.setNeedsFrameTick(parseJob ~= nil or treeJob ~= nil)
end

local function finishParse()
  local job = parseJob
  parseJob = nil
  if job == nil then
    updateTick()
    return
  end
  local result = job.result
  if result.error ~= nil then
    relayError = result.error
    updateTick()
    render()
    return
  end
  relayError = nil
  relays = result.relays
  relayFetched = result.fetched
  byHost, cityNames, countryNames = job.byHost, job.cityNames, job.countryNames
  providers = R.jobProviders(job)
  cityRelays = job.cityRelays
  relayGen += 1
  updateTick()
  render()
end

function onFrameTick(_dt)
  if parseJob ~= nil then
    if R.stepParse(parseJob, PARSE_ROWS) then finishParse() end
  elseif treeJob ~= nil then
    local job = treeJob
    if R.stepTree(job, TREE_ROWS) then
      treeJob = nil
      treeBase = job.countries
      treeCountries = R.pinFirst(treeBase, pinCc, pinCity)
      updateTick()
      render()
    end
  else
    updateTick()
  end
end

local function loadRelays(stamp)
  readFiles({ RELAYS_PATH }, function(_, contents)
    parseJob = R.beginParse(contents)
    parseStamp = stamp
    if parseJob.done then
      finishParse()
    else
      updateTick()
      render()
    end
  end, function() end, function() return true end)
end

local lastDns = nil

local function syncDnsDraft()
  local n = string.match(settings.dns or "", "^block:(%d+)$")
  if n ~= nil then
    dnsBlockMode = true
    dnsFlags = tonumber(n) or 0
  elseif settings.dns ~= nil then
    dnsBlockMode = false
  end
end

-- Re-reads status and settings (and the relay list when its stamp changed).
-- The first call per open also reads the favourites and recents.
local function reload(first, forceRelays)
  generation += 1
  local current = generation
  local paths = { STATUS_PATH, SETTINGS_PATH }
  local favPath, recentPath
  if first and dataDir ~= nil then
    favPath, recentPath = dataDir .. "/favourites.txt", dataDir .. "/recents.txt"
    table.insert(paths, favPath)
    table.insert(paths, recentPath)
  end
  local got = {}
  readFiles(paths, function(index, contents) got[index] = contents end, function()
    status = R.parseStatus(got[1])
    if pinPending then
      pinPending = false
      local up = status.state == "up"
      pinCc = up and status.country ~= "" and status.country or nil
      pinCity = up and status.city ~= "" and status.city or nil
      if treeBase ~= nil then treeCountries = R.pinFirst(treeBase, pinCc, pinCity) end
    end
    settings = R.parseKeyValue(got[2])
    if settings.dns ~= lastDns then
      lastDns = settings.dns
      syncDnsDraft()
    end
    if favPath then
      favourites = R.deserializeFavourites(got[3])
      recents = R.deserializeRecents(got[4])
    end
    loadedOnce = true
    render()
    local wanted = forceRelays or #relays == 0 or (status.relays_fetched ~= nil and status.relays_fetched ~= relayFetched)
    -- A parse already running for this stamp is not restarted by a reload.
    if wanted and not forceRelays and parseJob ~= nil and parseStamp == status.relays_fetched then wanted = false end
    if wanted then
      loadRelays(status.relays_fetched)
    end
  end, function() return current == generation end)
end

-- ── Persistence ──────────────────────────────────────────────────────────────

local function saveList(name, list)
  if dataDir == nil then
    if not dataWarned then
      dataWarned = true
      noctalia.notifyError(tr("error.title"), tr("error.no_data_dir"))
    end
    return
  end
  local ok, err = noctalia.writeFile(dataDir .. "/" .. name .. ".txt", R.serializeList(list))
  if not ok then noctalia.notifyError(tr("error.title"), tr("error.save_failed", { error = tostring(err) })) end
end

-- Rows shown in the Favourites view are fixed until the view is re-entered, so
-- un-starring does not shift the rows below the pointer (the row turns into "removed - undo").
local favSnap = nil
local function snapshotFavourites()
  favSnap = table.clone(favourites)
end

local function toggleFavourite(key)
  favourites = R.toggleFavourite(favourites, key)
  saveList("favourites", favourites)
  render()
end

local function pushRecent(entry)
  recents = R.pushRecent(recents, entry, 5)
  saveList("recents", recents)
end

-- ── Commands ─────────────────────────────────────────────────────────────────

local function setMessage(text, isError) message = { text = text, error = isError == true } end

local function locked() return next(busy) ~= nil end

-- Runs a whitelisted command. `id` names the control that shows the busy state.
-- onResult(result) runs for every finished command, onSuccess(result) only for exit 0.
local function run(action, args, id, onSuccess, onResult, forceRelays)
  local argv = R.argvFor(action, args)
  if argv == nil then
    noctalia.notifyError(tr("error.title"), tr("error.invalid"))
    return
  end
  if locked() then return end
  busy[id] = true
  message = nil
  render()
  local timeout = (action == "relays-refresh" or action == "check") and 60000 or 30000
  local accepted = noctalia.runAsync(argv, function(result)
    busy[id] = nil
    if onResult then onResult(result) end
    if result.exitCode == 0 then
      if onSuccess then onSuccess(result) end
    else
      local detail = R.firstLine(result.stderr)
      if detail == "" then detail = tr("error.exit_code", { code = result.exitCode }) end
      setMessage(detail, true)
      noctalia.notifyError(tr("error.title"), detail)
    end
    reload(false, forceRelays)
    render()
  end, timeout)
  if not accepted then
    busy[id] = nil
    setMessage(tr("error.not_started"), true)
    noctalia.notifyError(tr("error.title"), tr("error.not_started"))
    render()
  end
end

local function connectServer(host)
  run("use", { host }, "srv-" .. host, function()
    pushRecent(host)
    setMessage(tr("msg.connected", { name = host }))
  end)
end

local function connectLocation(loc)
  run("use-location", { loc }, "loc-" .. loc, function()
    pushRecent(loc)
    setMessage(tr("msg.connected", { name = cityNames[loc] or countryNames[loc] or loc }))
  end)
end

local function setSetting(key, value, id)
  run("set", { key, value }, id, function() setMessage(tr("msg.saved")) end)
end

-- ── Latency ──────────────────────────────────────────────────────────────────

local function pumpPings()
  while pingActive < MAX_PING and #pingQueue > 0 do
    local job = table.remove(pingQueue, 1)
    local argv = R.pingArgv(job.relay.ip)
    local function done(ms)
      pingActive -= 1
      pingPending[job.relay.hostname] = nil
      if ms ~= nil then
        R.recordLatency(latency, job.relay.hostname, ms, now())
        pingFailed[job.relay.hostname] = nil
      else
        pingFailed[job.relay.hostname] = now()
      end
      if job.group ~= nil and cityPinging[job.group] ~= nil then
        cityPinging[job.group] -= 1
        if cityPinging[job.group] <= 0 then cityPinging[job.group] = nil end
      end
      render()
      pumpPings()
    end
    pingActive += 1
    if argv == nil then
      done(nil)
    else
      local accepted = noctalia.runAsync(argv, function(result)
        done(if result.exitCode == 0 then R.parsePing(result.stdout) else nil)
      end, 3000)
      if not accepted then done(nil) end
    end
  end
end

-- Pings the active relays of `list`; `group` ties the pending count to a button.
local function measure(list, group)
  local count = 0
  for _, r in ipairs(list) do
    if r.active and R.validIpv4(r.ip) and not pingPending[r.hostname] then
      pingPending[r.hostname] = true
      table.insert(pingQueue, { relay = r, group = group })
      count += 1
    end
  end
  if count == 0 then return end
  if group ~= nil then cityPinging[group] = (cityPinging[group] or 0) + count end
  render()
  pumpPings()
end

local function latencyText(r)
  if pingPending[r.hostname] then return "\u{2026}" end
  local ms = R.latencyFor(latency, r.hostname, now())
  if ms ~= nil then return tr("latency.ms", { ms = math.floor(ms + 0.5) }) end
  local failedAt = pingFailed[r.hostname]
  if failedAt ~= nil and now() - failedAt <= R.LATENCY_TTL then return tr("latency.timeout") end
  return nil
end

-- ── Small view helpers ───────────────────────────────────────────────────────

local function has(hay, needle) return string.find(string.lower(hay), needle, 1, true) ~= nil end

local function fmtAge(seconds)
  if seconds < 60 then return tr("age.seconds", { n = seconds }) end
  if seconds < 3600 then return tr("age.minutes", { n = math.floor(seconds / 60) }) end
  if seconds < 86400 then return tr("age.hours", { n = math.floor(seconds / 3600) }) end
  return tr("age.days", { n = math.floor(seconds / 86400) })
end

local function connected()
  return status.state ~= "down" and status.name ~= nil and status.name ~= "" and status.name ~= "none"
end

local function currentExit() return status.exit or status.name end

local function isCurrentServer(host) return connected() and (host == status.name or host == status.exit) end

local function smallButton(text, glyph, variant, onClick, enabled, tooltip, key)
  return ui.button({
    key = key,
    text = text,
    glyph = glyph,
    variant = variant or "outline",
    controlSize = "sm",
    enabled = enabled ~= false,
    tooltip = tooltip,
    onClick = onClick,
  })
end

-- A command button: while its command runs it shows a spinner glyph and is disabled
-- (same text, so the row keeps its width).
local function commandButton(id, text, glyph, variant, onClick, enabled, tooltip)
  local isBusy = busy[id] == true
  return smallButton(text, isBusy and "loader-2" or glyph, variant, onClick,
    enabled ~= false and not isBusy and not locked(), tooltip, "cmd-" .. id)
end

local function iconButton(key, glyph, tooltip, onClick, enabled, variant)
  return ui.button({
    key = key,
    glyph = glyph,
    variant = variant or "ghost",
    controlSize = "sm",
    tooltip = tooltip,
    enabled = enabled ~= false,
    onClick = onClick,
  })
end

local function starButton(key, favKey)
  local on = R.isFavourite(favourites, favKey)
  return iconButton(key, on and "star-filled" or "star", tr(on and "actions.unstar" or "actions.star"),
    function() toggleFavourite(favKey) end, true, on and "primary" or "ghost")
end

local function labelNode(text, size, color, extra)
  local props = { text = text, fontSize = size, color = color or "on_surface", maxLines = 1 }
  if extra then for k, v in pairs(extra) do props[k] = v end end
  return ui.label(props)
end

local function card(key, children)
  return ui.column({
    key = key,
    gap = 6,
    padding = 8,
    paddingH = 12,
    fill = "surface_container",
    radius = 8 * radiusScale,
  }, children)
end

local function toggleRow(key, text, checked, onChange, enabled)
  return ui.row({ key = key, align = "center", gap = 8 }, {
    labelNode(text, 12, "on_surface", { flexGrow = 1 }),
    ui.toggle({ key = key .. "-toggle", checked = checked, enabled = enabled ~= false, onChange = function(v) onChange(v == "true") end }),
  })
end

-- ── Header card ──────────────────────────────────────────────────────────────

local function headerCard()
  local relay = if status.name then byHost[currentExit() or ""] else nil
  local place = ""
  local flagCc = nil
  if connected() then
    if relay then
      place = relay.city .. ", " .. relay.country
      flagCc = relay.cc
    else
      local parts = {}
      if status.city and status.city ~= "" then table.insert(parts, status.city) end
      if status.country and status.country ~= "" then table.insert(parts, status.country) end
      place = table.concat(parts, ", ")
      if status.country and string.match(status.country, "^%a%a$") then flagCc = status.country end
    end
  end
  local server
  if not connected() then
    server = tr("card.not_connected")
  elseif status.mode == "multihop" then
    server = tr("card.multihop", { entry = status.entry or "?", exit = currentExit() or "?" })
  else
    server = status.label or status.name or ""
  end
  local healthKey = if status.healthy == "yes" then "yes" elseif status.healthy == "waiting" then "waiting" else "no"
  local healthColor = if status.healthy == "yes" then "primary" elseif status.healthy == "waiting" then "secondary" else "error"
  local handshake = if status.handshake_age < 0 then tr("card.no_handshake") else tr("card.handshake", { age = fmtAge(status.handshake_age) })
  local exitIp = if status.exit_ip and status.exit_ip ~= "" then status.exit_ip else tr("card.no_ip")

  local buttons = {}
  if connected() then
    table.insert(buttons, commandButton("down", tr("actions.disconnect"), "plug-connected-x", "outline", function() run("down", {}, "down") end))
  else
    table.insert(buttons, commandButton("up", tr("actions.connect"), "plug-connected", "primary", function() run("up", {}, "up") end))
  end
  table.insert(buttons, commandButton("reconnect", tr("actions.reconnect"), "refresh", "outline", function() run("reconnect", {}, "reconnect") end, connected()))
  table.insert(buttons, commandButton("check", tr("actions.check"), "heartbeat", "outline", function()
    run("check", {}, "check", function(result)
      diag = R.limitLines((result.stdout or "") .. (result.stderr or ""), 60)
    end, function()
      setMessage(tr("msg.check_ok"))
      view = "settings" -- show the output in Diagnostics
    end)
  end))

  return card("header-card", {
    ui.row({ align = "center", gap = 10 }, {
      labelNode(flagCc and string.upper(flagCc) or "", 22, "on_surface"),
      ui.column({ gap = 2, flexGrow = 1 }, {
        labelNode(place ~= "" and place or tr("card.no_location"), 14, "on_surface", { fontWeight = "bold" }),
        labelNode(server, 12, "on_surface_variant"),
      }),
    }),
    ui.row({ gap = 12, align = "center" }, {
      labelNode(tr("card.exit_ip", { ip = exitIp }), 11, "on_surface_variant", { flexGrow = 1 }),
      labelNode(tr("health." .. healthKey), 11, healthColor),
      labelNode(handshake, 11, "on_surface_variant"),
    }),
    ui.row({ gap = 6, align = "center" }, buttons),
  })
end

-- ── Locations ────────────────────────────────────────────────────────────────

local function currentFilter()
  return {
    query = query,
    ownedOnly = ownedOnly,
    activeOnly = not showInactive,
    provider = if provider ~= "" then provider else nil,
  }
end

local function serverRow(r, indent)
  local current = isCurrentServer(r.hostname)
  local badges = {}
  if r.owned then table.insert(badges, tr("badge.owned")) end
  if r.daita then table.insert(badges, tr("badge.daita")) end
  if not r.active then table.insert(badges, tr("badge.inactive")) end
  local sub = r.provider
  if #badges > 0 then sub = sub .. " \u{b7} " .. table.concat(badges, " \u{b7} ") end
  local lat = latencyText(r)
  return ui.row({ key = "srv-" .. r.hostname, align = "center", gap = 4 }, {
    ui.spacer({ width = indent, flexGrow = 0 }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      labelNode((current and "\u{2713} " or "") .. string.upper(r.hostname), 12, current and "primary" or (r.active and "on_surface" or "on_surface_variant"), { fontWeight = current and "bold" or "normal" }),
      labelNode(sub, 10, "on_surface_variant"),
    }),
    lat and labelNode(lat, 11, "on_surface_variant") or ui.spacer({ width = 0, flexGrow = 0 }),
    starButton("star-srv-" .. r.hostname, "server:" .. r.hostname),
    commandButton("srv-" .. r.hostname, tr("actions.connect_short"), "plug-connected", current and "primary" or "outline",
      function() connectServer(r.hostname) end, r.active and not current),
  })
end

local function cityRow(country, city, open)
  local loc = country.code .. "-" .. city.code
  local currentCity = false
  for _, r in ipairs(city.relays) do
    if isCurrentServer(r.hostname) then
      currentCity = true
      break
    end
  end
  local fastest = R.fastest(city.relays, latency, now())
  local pinging = cityPinging[loc] ~= nil
  return ui.row({ key = "city-" .. loc, align = "center", gap = 2 }, {
    ui.spacer({ width = 14, flexGrow = 0 }),
    ui.button({
      key = "toggle-city-" .. loc,
      text = city.name .. "  \u{b7}  " .. #city.relays,
      glyph = open and "chevron-down" or "chevron-right",
      variant = currentCity and "primary" or "ghost",
      controlSize = "sm",
      contentAlign = "start",
      flexGrow = 1,
      onClick = function() expandedCity[loc] = not open; render() end,
    }),
    iconButton("measure-" .. loc, pinging and "loader-2" or "activity", tr("actions.measure"),
      function() measure(city.relays, loc) end, not pinging),
    iconButton("fastest-" .. loc, "bolt", fastest and tr("actions.fastest") or tr("actions.fastest_need"),
      function() if fastest then connectServer(fastest) end end, fastest ~= nil and not locked()),
    starButton("star-city-" .. loc, "city:" .. loc),
    commandButton("loc-" .. loc, tr("actions.connect_short"), "plug-connected", currentCity and "primary" or "outline",
      function() connectLocation(loc) end),
  })
end

local function locationsView()
  local nodes = {}
  table.insert(nodes, ui.input({ key = "search", value = query, placeholder = tr("search"), onChange = function(v) query = v or ""; render() end }))

  local options = { tr("filters.all_providers") }
  local selected = 0
  for i, p in ipairs(providers) do
    table.insert(options, p)
    if p == provider then selected = i end
  end
  table.insert(nodes, card("filters", {
    toggleRow("filter-owned", tr("filters.owned_only"), ownedOnly, function(v) ownedOnly = v; render() end),
    toggleRow("filter-inactive", tr("filters.show_inactive"), showInactive, function(v) showInactive = v; render() end),
    ui.row({ align = "center", gap = 8 }, {
      labelNode(tr("filters.provider"), 12, "on_surface", { flexGrow = 1 }),
      ui.select({
        key = "filter-provider",
        options = options,
        selectedIndex = selected,
        controlSize = "sm",
        onChange = function(_, text) provider = if text == options[1] then "" else text; render() end,
      }),
    }),
  }))

  local rows = {}
  if parseJob ~= nil then
    table.insert(rows, labelNode(tr("locations.loading"), 12, "on_surface_variant"))
  elseif #relays == 0 then
    table.insert(rows, ui.label({ text = relayError and tr("locations.unreadable") or tr("locations.empty"), color = "on_surface_variant", maxLines = 3 }))
  else
    local f = currentFilter()
    local sig = table.concat({ relayGen, f.query or "", tostring(f.ownedOnly), tostring(f.activeOnly), f.provider or "" }, "\1")
    if sig ~= treeSig then
      treeSig = sig
      treeJob = R.beginTree(relays, f)
      updateTick()
    end
    local tree = treeCountries
    if tree == nil then
      table.insert(rows, labelNode(tr("locations.loading"), 12, "on_surface_variant"))
      tree = {}
    end
    local shown = 0
    for _, c in ipairs(tree) do shown += c.count end
    if #tree == 0 and treeCountries ~= nil and treeJob == nil then
      table.insert(rows, labelNode(tr("no_match"), 12, "on_surface_variant"))
    end
    local searching = query ~= ""
    local currentCc = {}
    for _, host in ipairs({ status.name or "", status.exit or "" }) do
      local r = byHost[host]
      if r ~= nil and isCurrentServer(host) then currentCc[r.cc] = true end
    end
    for _, country in ipairs(tree) do
      local openCountry = expandedCountry[country.code]
      if openCountry == nil then openCountry = searching end
      local currentCountry = currentCc[country.code] == true
      table.insert(rows, ui.row({ key = "country-" .. country.code, align = "center", gap = 2 }, {
        ui.button({
          key = "toggle-country-" .. country.code,
          text = string.upper(country.code) .. "  " .. country.name .. "  \u{b7}  " .. country.count,
          glyph = openCountry and "chevron-down" or "chevron-right",
          variant = currentCountry and "primary" or "ghost",
          controlSize = "sm",
          contentAlign = "start",
          flexGrow = 1,
          onClick = function() expandedCountry[country.code] = not openCountry; render() end,
        }),
        starButton("star-country-" .. country.code, "country:" .. country.code),
        commandButton("loc-" .. country.code, tr("actions.connect_short"), "plug-connected", currentCountry and "primary" or "outline",
          function() connectLocation(country.code) end),
      }))
      if openCountry then
        for _, city in ipairs(country.cities) do
          local loc = country.code .. "-" .. city.code
          local openCity = expandedCity[loc]
          if openCity == nil then openCity = searching and shown <= AUTO_EXPAND_LIMIT end
          table.insert(rows, cityRow(country, city, openCity))
          if openCity then
            for _, r in ipairs(city.relays) do table.insert(rows, serverRow(r, 30)) end
          end
        end
      end
    end
  end
  table.insert(nodes, ui.scroll({ key = "tree", flexGrow = 1, gap = 3, align = "stretch" }, rows))
  return nodes
end

-- ── Favourites ───────────────────────────────────────────────────────────────

local function favouriteServers()
  local out = {}
  for _, host in ipairs(R.serversOf(favourites)) do
    if byHost[host] then table.insert(out, byHost[host]) end
  end
  return out
end

local function entryTitle(entry)
  local r = byHost[entry]
  if r then return string.upper(r.hostname), r.city .. ", " .. r.country, r end
  if cityNames[entry] then return cityNames[entry], tr("favourites.city"), nil end
  if countryNames[entry] then return countryNames[entry], tr("favourites.country"), nil end
  return string.upper(entry), "", nil
end

local function favouritesView()
  local nodes = {}
  local servers = favouriteServers()
  table.insert(nodes, ui.row({ align = "center", gap = 8 }, {
    labelNode(tr("favourites.title"), 13, "on_surface", { fontWeight = "bold", flexGrow = 1 }),
    smallButton(tr("actions.measure_text"), "activity", "outline", function() measure(servers, "favourites") end,
      #servers > 0 and cityPinging["favourites"] == nil, nil, "measure-favourites"),
  }))

  local rows = {}
  if #favourites == 0 then
    table.insert(rows, ui.label({ text = tr("favourites.empty"), fontSize = 12, color = "on_surface_variant", maxLines = 3 }))
  end
  if favSnap == nil then snapshotFavourites() end
  local shown = table.clone(favSnap :: {string})
  for _, key in ipairs(favourites) do
    if not table.find(shown, key) then table.insert(shown, key) end
  end
  for _, key in ipairs(shown) do
    local kind, rest = string.match(key, "^(%a+):(.+)$")
    if not R.isFavourite(favourites, key) then
      table.insert(rows, ui.row({ key = "fav-" .. key, align = "center", gap = 4 }, {
        labelNode(tr("favourites.removed", { name = cityNames[rest or ""] or countryNames[rest or ""] or string.upper(rest or key) }), 12, "on_surface_variant", { flexGrow = 1 }),
        smallButton(tr("actions.undo"), "arrow-back-up", "outline", function() toggleFavourite(key) end, true, nil, "undo-fav-" .. key),
      }))
    elseif kind == "server" then
      local r = byHost[rest]
      if r then
        table.insert(rows, serverRow(r, 0))
      else
        table.insert(rows, labelNode(string.upper(rest) .. "  \u{b7}  " .. tr("favourites.gone"), 12, "on_surface_variant", { key = "fav-" .. key }))
      end
    elseif kind == "city" or kind == "country" then
      local title = cityNames[rest] or countryNames[rest] or string.upper(rest)
      local fastest = nil
      if kind == "city" then
        fastest = R.fastest(cityRelays[rest] or {}, latency, now())
      end
      local actions = {
        starButton("star-fav-" .. key, key),
        commandButton("loc-" .. rest, tr("actions.connect_short"), "plug-connected", "outline", function() connectLocation(rest) end),
      }
      if kind == "city" then
        table.insert(actions, 1, iconButton("fastest-fav-" .. rest, "bolt", fastest and tr("actions.fastest") or tr("actions.fastest_need"),
          function() if fastest then connectServer(fastest) end end, fastest ~= nil and not locked()))
      end
      local children = {
        ui.column({ gap = 1, flexGrow = 1 }, {
          labelNode((kind == "country" and string.upper(rest) .. " " or "") .. title, 12, "on_surface"),
          labelNode(tr("favourites." .. kind), 10, "on_surface_variant"),
        }),
      }
      for _, a in ipairs(actions) do table.insert(children, a) end
      table.insert(rows, ui.row({ key = "fav-" .. key, align = "center", gap = 4 }, children))
    end
  end

  table.insert(rows, ui.separator({ orientation = "horizontal" }))
  table.insert(rows, labelNode(tr("favourites.recent"), 13, "on_surface", { fontWeight = "bold" }))
  if #recents == 0 then
    table.insert(rows, ui.label({ text = tr("favourites.recent_empty"), fontSize = 12, color = "on_surface_variant", maxLines = 2 }))
  end
  for _, entry in ipairs(recents) do
    local title, sub, relay = entryTitle(entry)
    local isHost = R.validHost(entry)
    table.insert(rows, ui.row({ key = "recent-" .. entry, align = "center", gap = 4 }, {
      ui.column({ gap = 1, flexGrow = 1 }, {
        labelNode(title, 12, "on_surface"),
        labelNode(sub, 10, "on_surface_variant"),
      }),
      commandButton("recent-" .. entry, tr("actions.connect_short"), "history", "outline", function()
        if isHost then connectServer(entry) else connectLocation(entry) end
      end, (relay == nil or relay.active)),
    }))
  end
  table.insert(nodes, ui.scroll({ key = "favourites-list", flexGrow = 1, gap = 4, align = "stretch" }, rows))
  return nodes
end

-- ── Settings ─────────────────────────────────────────────────────────────────

local function relayPicker(prefix, text, onQuery, selected, onPick, needMultihop)
  local nodes = {
    ui.input({ key = prefix .. "-search", value = text, placeholder = tr("settings.pick_search"), controlSize = "sm", onChange = function(v) onQuery(v or ""); render() end }),
  }
  local needle = string.lower(text)
  if needle ~= "" then
    local count = 0
    for _, r in ipairs(relays) do
      if count < MAX_PICK and r.active and (not needMultihop or r.multihop)
        and string.find(r.pick, needle, 1, true) ~= nil then
        count += 1
        table.insert(nodes, ui.button({
          key = prefix .. "-pick-" .. r.hostname,
          text = string.upper(r.hostname) .. "  \u{b7}  " .. r.city,
          glyph = selected == r.hostname and "check" or "world",
          variant = selected == r.hostname and "primary" or "ghost",
          controlSize = "sm",
          contentAlign = "start",
          onClick = function() onPick(r.hostname); render() end,
        }))
      end
    end
    if count == 0 then table.insert(nodes, labelNode(tr("no_match"), 11, "on_surface_variant")) end
  end
  return nodes
end

local function dnsSection()
  local dns = settings.dns or ""
  local isBlock = dnsBlockMode
  local function modeButton(id, text, glyph, active, onClick)
    return ui.button({ key = "dns-" .. id, text = text, glyph = busy["dns-" .. id] and "loader-2" or glyph,
      variant = active and "primary" or "outline", selected = active, controlSize = "sm", flexGrow = 1,
      enabled = not locked(), onClick = onClick })
  end
  local nodes = {
    labelNode(tr("settings.dns"), 13, "on_surface", { fontWeight = "bold" }),
    ui.row({ gap = 4 }, {
      modeButton("adguard", tr("dns.adguard"), "shield", not isBlock and dns == "adguard", function()
        dnsBlockMode = false
        setSetting("dns", "adguard", "dns-adguard")
      end),
      modeButton("mullvad", tr("dns.mullvad"), "world", not isBlock and dns == "mullvad", function()
        dnsBlockMode = false
        setSetting("dns", "mullvad", "dns-mullvad")
      end),
      modeButton("block", tr("dns.block"), "shield-check", isBlock, function() dnsBlockMode = true; render() end),
    }),
  }
  if isBlock then
    for _, flag in ipairs(DNS_FLAGS) do
      local name, bit = flag[1], flag[2]
      table.insert(nodes, toggleRow("dnsflag-" .. name, tr("dns.flag_" .. name), bit32.band(dnsFlags, bit) ~= 0, function(on)
        dnsFlags = if on then bit32.bor(dnsFlags, bit) else bit32.band(dnsFlags, bit32.bnot(bit))
        render()
      end))
    end
    local value = "block:" .. dnsFlags
    table.insert(nodes, commandButton("dns-apply", tr("actions.apply"), "check", "primary", function()
      setSetting("dns", value, "dns-apply")
    end, dnsFlags > 0 and dnsFlags < 64 and dns ~= value))
  end
  return card("dns-card", nodes)
end

local function failoverSection()
  local on = settings.failover == "on"
  local scope = settings.failover_scope or "city"
  local nodes = {
    labelNode(tr("settings.failover"), 13, "on_surface", { fontWeight = "bold" }),
    toggleRow("failover", tr("settings.failover_on"), on, function(v) setSetting("failover", v and "on" or "off", "failover") end, not locked()),
    ui.row({ gap = 4 }, {
      ui.button({ key = "scope-city", text = tr("settings.scope_city"), glyph = "map-pin", variant = scope == "city" and "primary" or "outline",
        selected = scope == "city", controlSize = "sm", flexGrow = 1, enabled = not locked(),
        onClick = function() setSetting("failover-scope", "city", "scope-city") end }),
      ui.button({ key = "scope-country", text = tr("settings.scope_country"), glyph = "world", variant = scope == "country" and "primary" or "outline",
        selected = scope == "country", controlSize = "sm", flexGrow = 1, enabled = not locked(),
        onClick = function() setSetting("failover-scope", "country", "scope-country") end }),
    }),
  }
  if status.failover_note and status.failover_note ~= "" then
    table.insert(nodes, ui.label({ text = status.failover_note, fontSize = 11, color = "on_surface_variant", maxLines = 2 }))
  end
  return card("failover-card", nodes)
end

local function multihopSection()
  local exitChoice = exitHost or currentExit()
  local exitDisplay = if exitHost then string.upper(exitHost) elseif connected() then tr("settings.exit_current", { name = string.upper(currentExit() or "") }) else tr("settings.exit_none")
  local nodes = {
    labelNode(tr("settings.multihop"), 13, "on_surface", { fontWeight = "bold" }),
    labelNode(tr("settings.entry", { name = entryHost and string.upper(entryHost) or tr("settings.not_chosen") }), 12, "on_surface"),
  }
  for _, n in ipairs(relayPicker("entry", entryQuery, function(v) entryQuery = v end, entryHost, function(h) entryHost = h end, false)) do table.insert(nodes, n) end
  table.insert(nodes, labelNode(tr("settings.exit", { name = exitDisplay }), 12, "on_surface"))
  for _, n in ipairs(relayPicker("exit", exitQuery, function(v) exitQuery = v end, exitHost, function(h) exitHost = h end, true)) do table.insert(nodes, n) end
  local canConnect = entryHost ~= nil and exitChoice ~= nil and R.commandFor("multihop", { entryHost, exitChoice }) ~= nil
  local row = {
    commandButton("multihop", tr("actions.connect_multihop"), "route", "primary", function()
      if entryHost and exitChoice then
        local exit = exitChoice
        run("multihop", { entryHost, exit }, "multihop", function()
          pushRecent(exit)
          setMessage(tr("msg.multihop", { entry = entryHost or "", exit = exit }))
        end)
      end
    end, canConnect),
  }
  if status.mode == "multihop" and currentExit() then
    table.insert(row, commandButton("single", tr("actions.single_hop"), "arrow-back-up", "outline", function()
      run("use", { currentExit() }, "single", function() setMessage(tr("msg.single_hop")) end)
    end))
  end
  table.insert(nodes, ui.row({ gap = 6 }, row))
  return card("multihop-card", nodes)
end

local function relayListSection()
  local age = if relayFetched then tr("settings.relay_age", { age = fmtAge(math.max(0, now() - relayFetched)), count = #relays }) else tr("settings.relay_none")
  return card("relays-card", {
    labelNode(tr("settings.relays"), 13, "on_surface", { fontWeight = "bold" }),
    ui.row({ align = "center", gap = 8 }, {
      labelNode(age, 12, "on_surface_variant", { flexGrow = 1 }),
      commandButton("relays-refresh", tr("actions.refresh"), "refresh", "outline", function()
        run("relays-refresh", {}, "relays-refresh", function() setMessage(tr("msg.relays_refreshed")) end, nil, true)
      end),
    }),
  })
end

local function diagSection()
  local nodes = {
    ui.row({ align = "center", gap = 8 }, {
      labelNode(tr("settings.diagnostics"), 13, "on_surface", { fontWeight = "bold", flexGrow = 1 }),
      commandButton("diag", tr("actions.run_check"), "stethoscope", "outline", function()
        run("check", {}, "diag", nil, function(result)
          diag = R.limitLines((result.stdout or "") .. (result.stderr or ""), 60)
        end)
      end),
    }),
  }
  if diag ~= "" then
    table.insert(nodes, ui.scroll({ key = "diag-output", height = 170, padding = 6, fill = "surface", radius = 6 * radiusScale, align = "stretch" }, {
      ui.label({ key = "diag-text", text = diag, fontSize = 11, fontFamily = "monospace", color = "on_surface" }),
    }))
  end
  return card("diag-card", nodes)
end

local function settingsView()
  return { ui.scroll({ key = "settings-list", flexGrow = 1, gap = 8, align = "stretch" }, {
    dnsSection(), failoverSection(), multihopSection(), relayListSection(), diagSection(),
  }) }
end

-- ── Render ───────────────────────────────────────────────────────────────────

render = function()
  local header = {
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold", color = "on_surface" }),
    }),
  }
  if closeButton then
    table.insert(header, ui.button({ glyph = "x", variant = "ghost", tooltip = tr("actions.close"), onClick = function() panel.close() end }))
  end

  local tabButtons = {}
  for _, id in ipairs(VIEWS) do
    table.insert(tabButtons, ui.button({
      key = "tab-" .. id,
      text = tr("tabs." .. id),
      glyph = ({ locations = "world", favourites = "star", settings = "settings" })[id],
      variant = id == view and "primary" or "ghost",
      selected = id == view,
      controlSize = "sm",
      flexGrow = 1,
      onClick = function() view = id; favSnap = nil; render() end,
    }))
  end

  local body = {
    ui.row({ align = "center", gap = 4 }, header),
    headerCard(),
    ui.row({ gap = 4, padding = 4, fill = "surface_container", radius = 8 * radiusScale }, tabButtons),
  }
  -- Always present (blank when idle) so the first status line does not push the list down under the pointer.
  table.insert(body, ui.label({ key = "message", text = message ~= nil and message.text or "\u{a0}", fontSize = 11, color = message ~= nil and message.error and "error" or "primary", maxLines = 2 }))
  local content = if view == "favourites" then favouritesView() elseif view == "settings" then settingsView() else locationsView()
  for _, node in ipairs(content) do table.insert(body, node) end

  -- With the opaque setting, content sits on a solid surface card so it stays
  -- readable over a translucent ("glass") panel.
  panel.render(ui.column({
    key = "mullvad-netns",
    flexGrow = 1,
    gap = 8,
    align = "stretch",
    fill = if opaque then "surface" else nil,
    radius = if opaque then 12 * radiusScale else nil,
    padding = if opaque then 12 else nil,
  }, body))
end

function onOpen(context)
  radiusScale = noctalia.getSetting("shell.corner_radius_scale") or 1
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  opaque = noctalia.getConfig("opaque_background") ~= false
  if dataDir == nil then dataDir = (noctalia.pluginDataDir()) end
  message = nil
  if table.find(VIEWS, context) then view = context end
  favSnap = nil
  pinPending = true
  render()
  reload(not loadedOnce)
end
