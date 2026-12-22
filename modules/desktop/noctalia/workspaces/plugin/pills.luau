--!nonstrict
-- The static workspaces as blank pills, sized and colored as bar.nix sets the built-in widget, or
-- the dynamic ones as labeled pills and an icon. A click on a pill switches to it; every other
-- click is the widget's `actions` in bar.nix.

local PREFIX = "dyn-"
local HEIGHT = 14
local WIDTH = 20
local ACTIVE_WIDTH = 31

local dynamic = noctalia.getConfig("dynamic")
local titlesFile = noctalia.getConfig("titles")
local workspaces = {}
local titles = {}
local hovered = nil

-- umbriel only knows the key ("dyn-n"). The title is in the JSON on the include's first line.
local function readTitles()
  local dir = noctalia.getenv("XDG_RUNTIME_DIR")
  local raw = dir and titlesFile ~= "" and noctalia.readFile(`{dir}/{titlesFile}`)
  local json = raw and string.match(raw, "^# niri%-dynamic%-workspaces: ([^\n]*)")
  local meta = json and noctalia.json.decode(json)
  local found = {}
  if type(meta) == "table" and type(meta.workspaces) == "table" then
    for name, workspace in meta.workspaces do
      found[name] = workspace.title
    end
  end
  return found
end

local function isDynamic(w)
  return w.named and string.sub(w.name, 1, #PREFIX) == PREFIX
end

local function shown(w)
  if w.output ~= barWidget.outputName() or isDynamic(w) ~= dynamic then
    return false
  end
  -- Umbriel keeps an empty unnamed workspace at the end.
  return w.named or w.active or w.occupied
end

local function before(a, b)
  if not dynamic and a.named ~= b.named then
    return a.named
  elseif not dynamic and a.named then
    return a.name < b.name
  end
  return a.index < b.index
end

local function colors(w)
  if hovered == w.id then
    return "hover", "on_hover"
  elseif w.active then
    return "primary", "on_primary"
  elseif w.urgent then
    return "error", "on_error"
  elseif w.occupied then
    return "on_surface/0.3", "on_surface"
  end
  return "on_surface/0.08", "on_surface/0.6"
end

local function switchTo(w)
  noctalia.umbriel.action(
    if w.named
      then { action = "workspace-switch", workspace = w.name }
      else { action = "workspace-switch", workspace = w.index, output = w.output }
  )
end

function onHover(state, key)
  if state == "true" then
    hovered = key
  elseif hovered == key then
    hovered = nil
  end
  render()
end

local function pill(w)
  local fill, text = colors(w)
  local title = titles[w.name]
  local key = string.upper(string.sub(w.name, #PREFIX + 1))
  local tooltip = if not dynamic then w.name elseif title then `{title} ({key})` else key
  return ui.row({
    key = w.id,
    align = "center",
    justify = "center",
    height = HEIGHT,
    minWidth = if w.active then ACTIVE_WIDTH else WIDTH,
    paddingH = if dynamic then 5 else 0,
    radius = 7,
    fill = fill,
    tooltip = tooltip,
    onHover = "onHover",
    onClick = function()
      switchTo(w)
    end,
  }, if dynamic then { ui.label({ text = title or key, fontSize = 10, maxWidth = 120, maxLines = 1, color = text }) } else {})
end

function render()
  local list = {}
  for _, w in workspaces do
    if shown(w) then
      table.insert(list, w)
    end
  end
  table.sort(list, before)

  local children = {}
  for _, w in list do
    table.insert(children, pill(w))
  end
  if dynamic then
    table.insert(children, ui.row({ key = "switcher", align = "center", tooltip = noctalia.tr("switcher"), onHover = "onHover" }, {
      ui.glyph({ name = "layout-dashboard", color = if hovered == "switcher" then "primary" else nil }),
    }))
  end
  barWidget.setVisible(#children > 0)
  barWidget.render((if barWidget.isVertical() then ui.column else ui.row)({ gap = 4, align = "center" }, children))
end

render()
noctalia.compositor.subscribe({ events = { "workspaces" } }, function(event, data)
  -- "reset" is a dropped connection: the list is stale, but a new one follows.
  if event == "workspaces" and type(data) == "table" then
    workspaces = data
    if dynamic then
      titles = readTitles()
    end
    render()
  end
end)
