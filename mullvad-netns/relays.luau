--!strict
-- Pure core of the Mullvad switcher: relay list, tree, filters, status, labels,
-- favourites, latency and the command whitelist. No host calls (no noctalia.*,
-- ui.*, os, io), so tests/relays_test.luau runs it with the plain luau CLI.

local M = {}

export type Relay = {
  hostname: string,
  cc: string,
  country: string,
  cityCode: string,
  city: string,
  active: boolean,
  owned: boolean,
  provider: string,
  ip: string,
  daita: boolean,
  multihop: boolean,
  weight: number,
}
export type RelayList = { fetched: number?, relays: { Relay }, skipped: number, error: string? }
export type City = { code: string, name: string, relays: { Relay } }
export type Country = { code: string, name: string, count: number, activeCount: number, cities: { City } }
export type Filter = { query: string?, ownedOnly: boolean?, activeOnly: boolean?, provider: string? }
export type Status = {
  state: string,
  healthy: string,
  mode: string,
  handshake_age: number,
  relays_fetched: number?,
  name: string?,
  label: string?,
  reason: string?,
  entry: string?,
  exit: string?,
  country: string?,
  city: string?,
  exit_ip: string?,
  dns_mode: string?,
  failover: string?,
  failover_note: string?,
  raw: { [string]: string },
}
export type Window = { focused: string, leaks: string, direct: string, vpn: string }
export type Health = { glyph: string, color: string, text: string }
export type Latency = { ms: number, at: number }

M.BACKEND = "sudo -n /usr/local/sbin/mullvad-netns"

-- Validation (mirrors the backend; the UI never builds a command from other text)

function M.validHost(s: any): boolean
  return type(s) == "string" and #s <= 64 and string.match(s, "^[a-z][a-z]%-[a-z0-9]+%-wg%-[a-z0-9%-]+$") ~= nil
end

function M.validLocation(s: any): boolean
  return type(s) == "string" and #s <= 32 and (string.match(s, "^[a-z][a-z]$") ~= nil or string.match(s, "^[a-z][a-z]%-[a-z0-9]+$") ~= nil and #s >= 5 and #s <= 11)
end

local function validCity(s: any): boolean
  return type(s) == "string" and string.match(s, "^[a-z][a-z]%-[a-z0-9]+$") ~= nil
end

local function validCountry(s: any): boolean
  return type(s) == "string" and string.match(s, "^[a-z][a-z]$") ~= nil
end

-- Key/value text

local function lines(text: string): { string }
  local out = {}
  for line in string.gmatch(text .. "\n", "(.-)\r?\n") do
    table.insert(out, line)
  end
  return out
end

function M.parseKeyValue(text: string?): { [string]: string }
  local out: { [string]: string } = {}
  for _, line in ipairs(lines(text or "")) do
    local k, v = string.match(line, "^([%w_]+)=(.*)$")
    if k ~= nil and v ~= nil then out[k] = v end
  end
  return out
end

function M.parseStatus(text: string?): Status
  local kv = M.parseKeyValue(text)
  return {
    state = kv.state or "down",
    healthy = kv.healthy or "no",
    mode = kv.mode or "single",
    handshake_age = tonumber(kv.handshake_age) or -1,
    relays_fetched = tonumber(kv.relays_fetched),
    name = kv.name,
    label = kv.label,
    reason = kv.reason,
    entry = kv.entry,
    exit = kv.exit,
    country = kv.country,
    city = kv.city,
    exit_ip = kv.exit_ip,
    dns_mode = kv.dns_mode,
    failover = kv.failover,
    failover_note = kv.failover_note,
    raw = kv,
  }
end

function M.parseWindow(text: string?): Window
  local kv = M.parseKeyValue(text)
  return {
    focused = kv.focused or "na",
    leaks = kv.leaks or "0",
    direct = kv.direct or "0",
    vpn = kv.vpn or "0",
  }
end

-- Relay list

local function fields(line: string): { string }
  local out = {}
  for f in string.gmatch(line .. "\t", "([^\t]*)\t") do
    table.insert(out, f)
  end
  return out
end

local function parseRelay(line: string): Relay?
  local f = fields(line)
  if #f ~= 12 then return nil end
  local host, cc = f[1], f[2]
  if not M.validHost(host) or not validCountry(cc) then return nil end
  for _, i in ipairs({ 6, 7, 10, 11 }) do
    if f[i] ~= "0" and f[i] ~= "1" then return nil end
  end
  local weight = tonumber(f[12])
  if weight == nil or f[4] == "" or f[3] == "" then return nil end
  return {
    hostname = host,
    cc = cc,
    country = f[3],
    cityCode = f[4],
    city = f[5],
    active = f[6] == "1",
    owned = f[7] == "1",
    provider = f[8],
    ip = f[9],
    daita = f[10] == "1",
    multihop = f[11] == "1",
    weight = weight,
  }
end

function M.parseTsv(text: string?): RelayList
  local result: RelayList = { fetched = nil, relays = {}, skipped = 0, error = nil }
  if text == nil or text == "" then
    result.error = "empty"
    return result
  end
  local all = lines(text)
  local fetched = string.match(all[1], "^#v1\tfetched=(%d+)$")
  if fetched == nil then
    result.error = "unsupported header"
    return result
  end
  result.fetched = tonumber(fetched)
  for i = 2, #all do
    local line = all[i]
    if line ~= "" then
      local relay = parseRelay(line)
      if relay then table.insert(result.relays, relay) else result.skipped += 1 end
    end
  end
  return result
end

function M.providers(relays: { Relay }): { string }
  local seen: { [string]: boolean } = {}
  local out = {}
  for _, r in ipairs(relays) do
    if r.provider ~= "" and not seen[r.provider] then
      seen[r.provider] = true
      table.insert(out, r.provider)
    end
  end
  table.sort(out)
  return out
end

local function has(hay: string, needle: string): boolean
  return string.find(string.lower(hay), needle, 1, true) ~= nil
end

function M.buildTree(relays: { Relay }, filter: Filter?): { Country }
  local f: Filter = filter or {}
  local query = string.lower(f.query or "")
  local activeOnly = f.activeOnly ~= false
  local countries: { Country } = {}
  local byCountry: { [string]: Country } = {}
  local byCity: { [string]: City } = {}
  for _, r in ipairs(relays) do
    local keep = (not activeOnly or r.active)
      and (not f.ownedOnly or r.owned)
      and (f.provider == nil or f.provider == "" or r.provider == f.provider)
      and (
        query == ""
        or has(r.country, query) or has(r.cc, query) or has(r.city, query)
        or has(r.cityCode, query) or has(r.hostname, query) or has(r.provider, query)
      )
    if keep then
      local country = byCountry[r.cc]
      if country == nil then
        country = { code = r.cc, name = r.country, count = 0, activeCount = 0, cities = {} }
        byCountry[r.cc] = country
        table.insert(countries, country)
      end
      local key = r.cc .. "-" .. r.cityCode
      local city = byCity[key]
      if city == nil then
        city = { code = r.cityCode, name = r.city, relays = {} }
        byCity[key] = city
        table.insert(country.cities, city)
      end
      table.insert(city.relays, r)
      country.count += 1
      if r.active then country.activeCount += 1 end
    end
  end
  return countries
end

-- Labels and health

local function countryOf(host: string?, byHost: { [string]: Relay }?): string?
  if host == nil or host == "" then return nil end
  local relay = if byHost then byHost[host] else nil
  if relay then return string.upper(relay.cc) end
  local cc = string.match(host, "^(%a%a)%-")
  return if cc then string.upper(cc) else nil
end

function M.shortLabel(status: Status, byHost: { [string]: Relay }?): string
  local name = status.name
  if status.state == "down" or name == nil or name == "" or name == "none" then return "off" end
  if status.mode == "multihop" then
    local entry = countryOf(status.entry, byHost)
    local exit = countryOf(status.exit or name, byHost)
    if entry and exit then return entry .. "\u{2192}" .. exit end
  end
  local cc, city, num = string.match(name, "^(%a%a)%-(%w+)%-wg%-([%w%-]+)$")
  if cc == nil then cc, city, num = string.match(name, "^(%a%a)%-(%w+)%-([%w%-]+)$") end
  if cc and city and num then return string.upper(cc .. "-" .. city .. "-" .. num) end
  return string.upper(string.sub(name, 1, 12))
end

-- Same precedence as the v1 widget paint().
function M.healthView(status: Status, window: Window, label: string?): Health
  local ok = status.healthy == "yes"
  local checking = status.healthy == "waiting"
  local text = label or status.label or "off"
  local color = if ok then "primary" elseif checking then "secondary" else "error"
  local glyph = if ok then "shield" else "shield-off"
  if window.leaks ~= "0" or window.focused == "leak" then
    return { glyph = "shield-off", color = "error", text = "OFF" }
  elseif window.focused == "direct" then
    return { glyph = "shield-off", color = "secondary", text = "direct" }
  elseif window.focused == "vpn" and ok then
    return { glyph = "shield", color = "primary", text = label or status.label or "VPN" }
  end
  return { glyph = glyph, color = color, text = text }
end

-- Favourites and recents

function M.validFavouriteKey(key: any): boolean
  if type(key) ~= "string" then return false end
  local kind, rest = string.match(key, "^(%a+):(.+)$")
  if kind == "server" then return M.validHost(rest) end
  if kind == "city" then return validCity(rest) end
  if kind == "country" then return validCountry(rest) end
  return false
end

function M.isFavourite(list: { string }, key: string): boolean
  return table.find(list, key) ~= nil
end

function M.toggleFavourite(list: { string }, key: string): { string }
  local out = {}
  local found = false
  for _, k in ipairs(list) do
    if k == key then found = true else table.insert(out, k) end
  end
  if not found and M.validFavouriteKey(key) then table.insert(out, key) end
  return out
end

function M.pushRecent(list: { string }, entry: string, max: number?): { string }
  local limit = max or 5
  local out = {}
  if not (M.validHost(entry) or M.validLocation(entry)) then
    for i, v in ipairs(list) do
      if i <= limit then table.insert(out, v) end
    end
    return out
  end
  table.insert(out, entry)
  for _, v in ipairs(list) do
    if v ~= entry and #out < limit then table.insert(out, v) end
  end
  return out
end

function M.serializeList(list: { string }): string
  local out = {}
  for _, v in ipairs(list) do
    table.insert(out, v .. "\n")
  end
  return table.concat(out)
end

local function deserialize(text: string?, valid: (string) -> boolean): { string }
  local out = {}
  local seen: { [string]: boolean } = {}
  for _, line in ipairs(lines(text or "")) do
    if valid(line) and not seen[line] then
      seen[line] = true
      table.insert(out, line)
    end
  end
  return out
end

function M.deserializeFavourites(text: string?): { string }
  return deserialize(text, M.validFavouriteKey)
end

function M.deserializeRecents(text: string?): { string }
  return deserialize(text, function(s: string): boolean
    return M.validHost(s) or M.validLocation(s)
  end)
end

-- Latency

M.LATENCY_TTL = 600

function M.recordLatency(cache: { [string]: Latency }, host: string, ms: number, now: number)
  cache[host] = { ms = ms, at = now }
end

function M.latencyFor(cache: { [string]: Latency }, host: string, now: number, ttl: number?): number?
  local e = cache[host]
  if e == nil or now - e.at > (ttl or M.LATENCY_TTL) then return nil end
  return e.ms
end

function M.fastest(relays: { Relay }, cache: { [string]: Latency }, now: number): string?
  local best: string? = nil
  local bestMs = math.huge
  for _, r in ipairs(relays) do
    if r.active then
      local ms = M.latencyFor(cache, r.hostname, now)
      if ms ~= nil and ms < bestMs then
        best, bestMs = r.hostname, ms
      end
    end
  end
  return best
end

function M.parsePing(output: string?): number?
  if output == nil then return nil end
  local ms = string.match(output, "time[=<]%s*([%d%.]+)%s*ms")
  return tonumber(ms)
end

function M.flag(cc: string?): string
  if cc == nil then return "" end
  if string.match(cc, "^%a%a$") == nil then return string.upper(cc) end
  local a, b = string.byte(string.upper(cc), 1, 2)
  return utf8.char(0x1F1E6 + a - 65, 0x1F1E6 + b - 65)
end

-- Command whitelist

local function noArgs(args: { any }): boolean
  return #args == 0
end

function M.commandFor(action: string, args: { any }?): string?
  local a: { any } = args or {}
  local base = M.BACKEND .. " "
  if action == "up" or action == "down" or action == "reconnect" or action == "check" or action == "relays-refresh" then
    return if noArgs(a) then base .. action else nil
  elseif action == "use" then
    return if #a == 1 and M.validHost(a[1]) then base .. "use " .. a[1] else nil
  elseif action == "use-location" then
    return if #a == 1 and M.validLocation(a[1]) then base .. "use-location " .. a[1] else nil
  elseif action == "multihop" then
    if #a == 2 and M.validHost(a[1]) and M.validHost(a[2]) and a[1] ~= a[2] then
      return base .. "multihop " .. a[1] .. " " .. a[2]
    end
    return nil
  elseif action == "cycle" then
    return if #a == 1 and (a[1] == "next" or a[1] == "prev") then base .. "cycle " .. a[1] else nil
  elseif action == "set" and #a == 2 and type(a[1]) == "string" and type(a[2]) == "string" then
    local key, val = a[1], a[2]
    if key == "dns" then
      if val == "adguard" or val == "mullvad" then return base .. "set dns " .. val end
      local n = string.match(val, "^block:([1-9]%d?)$")
      local num = tonumber(n)
      if n ~= nil and num ~= nil and num <= 63 then return base .. "set dns block:" .. n end
    elseif key == "failover" and (val == "on" or val == "off") then
      return base .. "set failover " .. val
    elseif key == "failover-scope" and (val == "city" or val == "country") then
      return base .. "set failover-scope " .. val
    end
  end
  return nil
end

-- UI helpers (pure)

-- argv for a whitelisted command: commandFor's text split on spaces (all of its
-- tokens are validated and contain no whitespace), so it can run without a shell.
function M.argvFor(action: string, args: { any }?): { string }?
  local cmd = M.commandFor(action, args)
  if cmd == nil then return nil end
  local out = {}
  for word in string.gmatch(cmd, "%S+") do table.insert(out, word) end
  return out
end

function M.validIpv4(s: any): boolean
  if type(s) ~= "string" then return false end
  local a, b, c, d = string.match(s, "^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if a == nil or b == nil or c == nil or d == nil then return false end
  for _, part in ipairs({ a, b, c, d }) do
    local n = tonumber(part)
    if n == nil or n > 255 or #part > 3 then return false end
  end
  return true
end

function M.pingArgv(ip: any): { string }?
  if not M.validIpv4(ip) then return nil end
  return { "ping", "-c1", "-W1", "-n", ip :: string }
end

function M.firstLine(text: string?): string
  local line = string.match(text or "", "^%s*([^\r\n]*)") or ""
  return line
end

function M.limitLines(text: string?, max: number): string
  local out = {}
  local total = 0
  for _, line in ipairs(lines(text or "")) do
    total += 1
    if total <= max then table.insert(out, line) end
  end
  while #out > 0 and out[#out] == "" do table.remove(out) end
  local more = total - max
  if more > 0 and #out > 0 then table.insert(out, "\u{2026} (" .. more .. " more)") end
  return table.concat(out, "\n")
end

-- Next or previous server in a favourites list; wraps, and starts at an end when
-- the current server is not in the list.
function M.cycleHost(hosts: { string }, current: string?, dir: string): string?
  if #hosts == 0 then return nil end
  local idx = if current then table.find(hosts, current) else nil
  if idx == nil then
    return if dir == "next" then hosts[1] else hosts[#hosts]
  end
  local n = if dir == "next" then idx % #hosts + 1 else (idx - 2) % #hosts + 1
  return hosts[n]
end

function M.serversOf(favourites: { string }): { string }
  local out = {}
  for _, k in ipairs(favourites) do
    local host = string.match(k, "^server:(.+)$")
    if host and M.validHost(host) then table.insert(out, host) end
  end
  return out
end

-- Incremental parse for hosts with a CPU budget per callback.
export type ParseJob = { lines: { string }, nextIndex: number, result: RelayList, done: boolean }

function M.beginParse(text: string?): ParseJob
  local result: RelayList = { fetched = nil, relays = {}, skipped = 0, error = nil }
  local job: ParseJob = { lines = {}, nextIndex = 2, result = result, done = false }
  if text == nil or text == "" then
    result.error = "empty"
    job.done = true
    return job
  end
  job.lines = lines(text)
  local fetched = string.match(job.lines[1], "^#v1\tfetched=(%d+)$")
  if fetched == nil then
    result.error = "unsupported header"
    job.done = true
    return job
  end
  result.fetched = tonumber(fetched)
  return job
end

-- Parses up to `rows` more lines; returns true when the job is finished.
function M.stepParse(job: ParseJob, rows: number): boolean
  if job.done then return true end
  local last = math.min(#job.lines, job.nextIndex + rows - 1)
  for i = job.nextIndex, last do
    local line = job.lines[i]
    if line ~= "" then
      local relay = parseRelay(line)
      if relay then table.insert(job.result.relays, relay) else job.result.skipped += 1 end
    end
  end
  job.nextIndex = last + 1
  if job.nextIndex > #job.lines then job.done = true end
  return job.done
end

return M
