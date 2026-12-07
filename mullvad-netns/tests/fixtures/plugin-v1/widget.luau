local STATUS = "/run/mullvad-netns/status"
local INDEX = "/var/lib/mullvad-netns/servers"

local function read_status()
  local raw = noctalia.readFile(STATUS)
  local status = { name = "none", label = "off", state = "down", handshake_age = -1 }
  if not raw then
    return status
  end
  for line in string.gmatch(raw, "[^\n]+") do
    local key, value = string.match(line, "^([%w_]+)=(.*)$")
    if key == "handshake_age" then
      status.handshake_age = tonumber(value) or -1
    elseif key then
      status[key] = value
    end
  end
  return status
end

local function read_window()
  local runtime = noctalia.getenv("XDG_RUNTIME_DIR") or ""
  local raw = runtime ~= "" and noctalia.readFile(runtime .. "/mullvad-window") or nil
  local window = { focused = "na", leaks = "0", direct = "0", vpn = "0" }
  if not raw then
    return window
  end
  for line in string.gmatch(raw, "[^\n]+") do
    local key, value = string.match(line, "^([%w_]+)=(.*)$")
    if key then
      window[key] = value
    end
  end
  return window
end

local function paint()
  local status = read_status()
  local window = read_window()
  local tunnel_ok = status.healthy == "yes"
  local checking = status.healthy == "waiting"
  local text = status.label or "off"
  local color = tunnel_ok and "primary" or (checking and "secondary" or "error")
  local glyph = tunnel_ok and "shield" or "shield-off"
  if window.leaks ~= "0" or window.focused == "leak" then
    text = "OFF"
    color = "error"
    glyph = "shield-off"
  elseif window.focused == "direct" then
    text = "direct"
    color = "secondary"
    glyph = "shield-off"
  elseif window.focused == "vpn" and tunnel_ok then
    text = status.label or "VPN"
    color = "primary"
    glyph = "shield"
  end
  barWidget.setGlyph(glyph)
  barWidget.setText(text)
  barWidget.setColor(color, "script")
  barWidget.setGlyphColor(color, "script")
  local age = status.handshake_age
  local age_text = age < 0 and "no handshake" or (tostring(age) .. "s ago")
  barWidget.setTooltip({
    { "Server", status.name or "none" },
    { "Connectivity", status.reason or status.state or "down" },
    { "Handshake", age_text },
    { "Focused Chrome", window.focused or "none" },
    { "Windows on VPN", window.vpn or "0" },
    { "Windows off VPN", window.leaks or "0" },
    { "Border", "blue = this window is on Mullvad; red = it is not" },
    { "Click", "choose a server" },
    { "Scroll", "cycle servers" },
  })
end

noctalia.setUpdateInterval(2000)
paint()

function update()
  paint()
end

function onClick()
  noctalia.togglePanel("magnus/mullvad-netns:picker")
end

local function servers()
  local raw = noctalia.readFile(INDEX)
  local list = {}
  if not raw then
    return list
  end
  for line in string.gmatch(raw, "[^\n]+") do
    if string.match(line, "^[A-Za-z0-9][A-Za-z0-9._-]*$") then
      table.insert(list, line)
    end
  end
  return list
end

function onScroll(axis, steps, startsGesture)
  if axis ~= "vertical" or not startsGesture then
    return
  end
  local direction = steps > 0 and "next" or "prev"
  noctalia.runAsync("sudo /usr/local/sbin/mullvad-netns cycle " .. direction, function(result)
    if result.exitCode ~= 0 then
      noctalia.notifyError("Mullvad", result.stderr ~= "" and result.stderr or "could not switch server")
    end
    paint()
  end)
end
