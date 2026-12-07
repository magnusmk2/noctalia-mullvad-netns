local INDEX = "/var/lib/mullvad-netns/servers"
local STATUS = "/run/mullvad-netns/status"
local COUNTRY_NAMES = {
  ie = "Ireland",
  nl = "Netherlands",
}
local expanded = {}

local function read_lines(path)
  local raw = noctalia.readFile(path)
  local list = {}
  if not raw then
    return list
  end
  for line in string.gmatch(raw, "[^\n]+") do
    table.insert(list, line)
  end
  return list
end

local function current_name()
  for _, line in ipairs(read_lines(STATUS)) do
    local name = string.match(line, "^name=(.*)$")
    if name then
      return name
    end
  end
  return ""
end

local function short_name(name)
  local loc, num = string.match(name, "^([^-]+).-(%d+)$")
  if loc and num then
    return string.upper(loc) .. "-" .. num
  end
  return name
end

local function country_code(name)
  return string.match(name, "^([a-z][a-z])%-") or "other"
end

local function country_name(code)
  return COUNTRY_NAMES[code] or string.upper(code)
end

local function render()
  local current = current_name()
  local rows = {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.label({ text = "Mullvad", fontSize = 16, fontWeight = "bold", color = "primary", flexGrow = 1 }),
      ui.button({ glyph = "x", variant = "ghost", onClick = "close_panel" }),
    }),
    ui.label({
      text = "Chrome only. The rest of the machine stays on your normal connection.",
      fontSize = 12,
      color = "on_surface_variant",
      maxLines = 2,
    }),
  }
  local groups = {}
  for _, name in ipairs(read_lines(INDEX)) do
    if string.match(name, "^[A-Za-z0-9][A-Za-z0-9._-]*$") then
      local code = country_code(name)
      groups[code] = groups[code] or {}
      table.insert(groups[code], name)
    end
  end

  local countries = {}
  for code in pairs(groups) do
    table.insert(countries, code)
  end
  table.sort(countries)

  if #countries == 0 then
    table.insert(rows, ui.label({ text = "No servers installed.", color = "error" }))
  else
    local picker_rows = {}
    for _, code in ipairs(countries) do
      local servers = groups[code]
      local selected_name = nil
      for _, name in ipairs(servers) do
        if name == current then
          selected_name = name
          break
        end
      end

      if expanded[code] == nil then
        expanded[code] = false
      end

      local is_expanded = expanded[code]
      local heading = country_name(code) .. " · " .. tostring(#servers)
      if selected_name then
        heading = heading .. " · current: " .. short_name(selected_name)
      end
      table.insert(picker_rows, ui.button({
        key = "country-" .. code,
        text = heading,
        glyph = is_expanded and "chevron-down" or "chevron-right",
        variant = selected_name and "primary" or "outline",
        contentAlign = "start",
        onClick = function()
          expanded[code] = not expanded[code]
          render()
        end,
      }))

      if is_expanded then
        for _, name in ipairs(servers) do
          local selected = name == current
          table.insert(picker_rows, ui.button({
            key = name,
            text = short_name(name),
            glyph = selected and "check" or "world",
            variant = selected and "primary" or "outline",
            contentAlign = "start",
            onClick = function()
              switch_to(name)
            end,
          }))
        end
      end
    end
    table.insert(rows, ui.scroll({ flexGrow = 1, minHeight = 0, gap = 6, align = "stretch" }, picker_rows))
  end
  table.insert(rows, ui.label({
    text = "Drop a new .conf in /etc/wireguard/mullvad.d and run mullvad-netns refresh.",
    fontSize = 11,
    color = "on_surface_variant",
    maxLines = 3,
  }))
  panel.render(ui.column({
    key = "mullvad-picker",
    flexGrow = 1,
    gap = 8,
    padding = 12,
    align = "stretch",
    fill = "surface",
    radius = 12,
  }, rows))
end

function switch_to(name)
  noctalia.runAsync("sudo /usr/local/sbin/mullvad-netns use " .. name, function(result)
    if result.exitCode ~= 0 then
      noctalia.notifyError("Mullvad", result.stderr ~= "" and result.stderr or "could not switch server")
      return
    end
    noctalia.notify("Mullvad", "Chrome is now using " .. short_name(name))
    render()
  end)
end

function close_panel()
  panel.close()
end

function onOpen()
  render()
end
