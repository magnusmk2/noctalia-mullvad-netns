-- Host stubs for tests/panel_test.sh: an in-memory filesystem, a recording
-- runAsync, and recorders for ui.*, panel.* and barWidget.*. panel_test.sh
-- concatenates this file, relays.luau (inlined in place of require), the script
-- under test and its cases into one chunk, so the script sees these globals.

local files = {}
local reads = { inFlight = 0, peak = 0, queue = {}, log = {} }
local commands = {} -- every runAsync argv, joined with spaces
local pings = { active = 0, peak = 0 }
local errors = {} -- notifyError calls
local tree = nil
local frameTicks = false
local tickCount = 0
local bar = { glyph = nil, text = nil, color = nil, glyphColor = nil, tooltip = nil, intervals = {} }

local function runQueue()
  local guard = 0
  while guard < 1000 do
    guard += 1
    if #reads.queue > 0 then
      local job = table.remove(reads.queue, 1)
      job()
    elseif frameTicks and onFrameTick ~= nil then
      tickCount += 1
      onFrameTick(16)
    else
      break
    end
  end
end

noctalia = {
  tr = function(key, subst)
    local text = key
    local names = {}
    for name in pairs(subst or {}) do table.insert(names, name) end
    table.sort(names)
    for _, name in ipairs(names) do text ..= " " .. name .. "=" .. tostring(subst[name]) end
    return text
  end,
  getenv = function(name)
    if name == "XDG_RUNTIME_DIR" then return "/run/user/1000" end
    return nil
  end,
  getSetting = function(path) return H.settings[path] end,
  getConfig = function(key) return H.config[key] end,
  readFile = function(path)
    if files[path] == nil then return nil, "not found" end
    return files[path], nil
  end,
  readFileAsync = function(path, callback)
    if reads.inFlight >= 4 or H.refuseReads then return false end
    reads.inFlight += 1
    reads.peak = math.max(reads.peak, reads.inFlight)
    reads.log[path] = (reads.log[path] or 0) + 1
    table.insert(reads.queue, function()
      reads.inFlight -= 1
      callback(files[path])
    end)
    return true
  end,
  writeFile = function(path, contents)
    files[path] = contents
    return true, nil
  end,
  pluginDataDir = function() return "/srv/data", nil end,
  setUpdateInterval = function(ms) table.insert(bar.intervals, ms) end,
  togglePanel = function(id) H.toggled = id end,
  notifyError = function(title, body) table.insert(errors, { title = title, body = body }) end,
  runAsync = function(argv, callback, timeoutMs)
    assert(type(argv) == "table", "runAsync must get an argv table")
    local isPing = argv[1] == "ping"
    table.insert(commands, table.concat(argv, " "))
    if isPing then
      pings.active += 1
      pings.peak = math.max(pings.peak, pings.active)
    end
    local result = H.respond(argv)
    table.insert(reads.queue, function()
      if isPing then pings.active -= 1 end
      if callback then callback(result) end
    end)
    return true
  end,
}

local function node(kind)
  return function(props, children) return { kind = kind, props = props or {}, children = children or {} } end
end
ui = {}
for _, kind in ipairs({ "column", "row", "scroll", "box", "label", "glyph", "image", "separator", "spacer", "button", "input", "toggle", "select" }) do
  ui[kind] = node(kind)
end
panel = {
  render = function(root) tree = root end,
  close = function() H.closed = true end,
  setNeedsFrameTick = function(on) frameTicks = on end,
}
barWidget = {
  setGlyph = function(v) bar.glyph = v end,
  setText = function(v) bar.text = v end,
  setColor = function(v) bar.color = v end,
  setGlyphColor = function(v) bar.glyphColor = v end,
  setTooltip = function(v) bar.tooltip = v end,
}

H = {
  config = {},
  settings = {},
  files = files,
  reads = reads,
  commands = commands,
  pings = pings,
  errors = errors,
  bar = bar,
  flush = runQueue,
  ticks = function() return tickCount end,
  tree = function() return tree end,
  -- Default command result; cases replace it to simulate output or failure.
  respond = function(_argv) return { exitCode = 0, stdout = "", stderr = "", timedOut = false } end,
}

function H.find(predicate, root)
  root = root or tree
  if root == nil then return nil end
  if predicate(root) then return root end
  for _, child in ipairs(root.children) do
    local found = H.find(predicate, child)
    if found then return found end
  end
  return nil
end

function H.byKey(key) return H.find(function(n) return n.props.key == key end) end
function H.labelContaining(text)
  return H.find(function(n) return n.kind == "label" and n.props.text ~= nil and string.find(n.props.text, text, 1, true) ~= nil end)
end
function H.click(n)
  assert(n, "node not found")
  n.props.onClick()
  H.flush()
end
function H.clickKey(key) H.click(H.byKey(key)) end
function H.change(key, value)
  local n = H.byKey(key)
  assert(n, "node not found: " .. key)
  n.props.onChange(value)
  H.flush()
end
-- Keys of a container's direct children, for layout-stability checks.
function H.childKeys(key)
  local n = H.byKey(key)
  local out = {}
  for _, c in ipairs(n.children) do table.insert(out, tostring(c.props.key)) end
  return table.concat(out, ",")
end
function H.lastCommand() return commands[#commands] end
