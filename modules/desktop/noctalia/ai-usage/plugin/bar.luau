--!nonstrict
-- Each account's logo over a line: what the limit to watch has left, neutral until it runs over
-- pace. Only the most urgent account gets a countdown, so the pill has two widths. Click for
-- the panel, right click to refresh past ai-usage's cache.

local usage = require("./usage.luau")

local ICON = 14
local LINE = 3

local overColor = noctalia.getConfig("over_pace_color")
local hidden = {}
for _, id in noctalia.getConfig("hidden_providers") or {} do
  hidden[id] = true
end

local snapshot = noctalia.state.get("usage")

local function logo(p)
  local mark = if p.icon
    then ui.image({ path = `icons/{p.icon}.svg`, width = ICON, height = ICON, fit = "contain" })
    else ui.label({ text = p.short, fontSize = 10, fontWeight = "bold", color = "on_surface_variant" })
  if not p.badge then
    return ui.row({ height = ICON, align = "center", justify = "center" }, { mark })
  end
  -- Tells apart accounts that share a logo (Claude and Claude work).
  return ui.row({ height = ICON, align = "end" }, {
    mark,
    ui.label({ text = p.badge, fontSize = 8, fontWeight = "bold", color = "on_surface" }),
  })
end

local function account(p)
  local w = usage.watch(p)
  local left = if w then usage.left(w) else 0
  local empty = w ~= nil and w.pace == "exhausted"
  local width = if p.badge then 20 else 16
  local unused = w ~= nil and usage.unused(w)
  -- Faded: its numbers are old or missing. Dimmed: nothing used, so nothing to measure.
  local opacity = if p.error or snapshot.error then 0.4 elseif unused then 0.6 else 1
  return ui.column({ gap = 2, align = "center", opacity = opacity }, {
    logo(p),
    -- The box keeps the logo level with the others.
    if unused then ui.box({ width = width, height = LINE }) else ui.progress({
      width = width,
      height = LINE,
      radius = LINE / 2,
      -- Nothing left leaves no fill to color, so the whole line turns.
      progress = if empty then 1 else left / 100,
      fill = if w then usage.paceColor(w, overColor, "on_surface") else "on_surface",
      track = "on_surface/0.2",
    }),
  })
end

local function tooltip(providers, now)
  local rows = {}
  for _, p in providers do
    local w = usage.watch(p)
    local value = if w then usage.summary(w, now) else "no limits"
    if p.error then
      value = if p.stale then `{value}, from {usage.clock(usage.parseTime(p.fetchedAt), now)}` else p.error
    end
    table.insert(rows, { key = p.name, value = value })
  end
  return rows
end

local function render()
  local container = if barWidget.isVertical() then ui.column else ui.row
  local providers = if snapshot then snapshot.providers else {}
  local now = usage.now()
  local urgent, limit
  if snapshot and not snapshot.error then
    urgent, limit = usage.alert(providers, hidden)
  end
  local items = {}
  for _, p in providers do
    if not hidden[p.id] then
      local children = { account(p) }
      if p == urgent then
        local left = usage.countdown((usage.changesAt(limit) or now) - now)
        table.insert(children, ui.label({ text = left, fontSize = 12, fontWeight = "medium", color = "on_surface" }))
      end
      table.insert(items, container({ key = p.id, gap = 5, align = "center" }, children))
    end
  end

  if #items == 0 then
    -- Nothing yet, or ai-usage itself failed.
    local failed = snapshot ~= nil and snapshot.error ~= nil
    items = {
      ui.glyph({ name = if failed then "alert-triangle" else "gauge", color = if failed then "error" else nil }),
    }
  end
  barWidget.render(container({ gap = 10, align = "center" }, items))

  if snapshot and snapshot.error then
    barWidget.setTooltip(snapshot.error)
  elseif #providers > 0 then
    barWidget.setTooltip(tooltip(providers, now))
  else
    barWidget.setTooltip("AI usage: loading")
  end
end

noctalia.state.watch("usage", function(value)
  snapshot = value
  render()
end)

-- The countdown moves between fetches.
noctalia.setUpdateInterval(30000)

function update()
  render()
end

function onClick()
  noctalia.togglePanel("fireproof/ai-usage:panel")
end

function onRightClick()
  noctalia.state.set("refresh", noctalia.nowMs())
end

render()
