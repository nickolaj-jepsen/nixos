--!nonstrict
-- Each provider's logo and its pace rings: one pair per fetch, the short window outside and
-- the long one inside, neutral until a window runs over pace. Click for the panel, right
-- click to refresh past ai-usage's cache.

local usage = require("./usage.luau")

local ICON = 14
local RING = 18
local THICKNESS = 2.75
-- The inner ring sits inside the outer one's stroke with half a stroke between them.
local INNER = RING - THICKNESS * 3

local overColor = noctalia.getConfig("over_pace_color")
local hidden = {}
for _, id in noctalia.getConfig("hidden_providers") or {} do
  hidden[id] = true
end

local snapshot = noctalia.state.get("usage")

-- A zero-width row after a node, holding `child` shifted back over it: a stack without
-- taking room. `dx`/`dy` move the child's center from the row's left edge.
local function overlay(height, dx, dy, child)
  return ui.row({ width = 0, height = height, align = "center" }, {
    ui.row({ translateX = dx, translateY = dy, align = "center" }, { child }),
  })
end

local function ring(w, size)
  return ui.ring({
    progress = if w then math.clamp(w.usedPct / 100, 0, 1) else 0,
    fill = usage.paceColor(w, overColor),
    track = "on_surface/0.18",
    thickness = THICKNESS,
    width = size,
    height = size,
  })
end

local function ringPair(pair)
  local children = { ring(pair.outer, RING) }
  if pair.inner then
    -- ui.ring has no inner radius, so the inner ring is drawn over the outer one.
    table.insert(children, overlay(RING, -(RING + INNER) / 2, 0, ring(pair.inner, INNER)))
  end
  -- Its fetch failed: the numbers are old, or missing.
  return ui.row({ align = "center", opacity = if pair.failed then 0.45 else 1 }, children)
end

local function logo(p)
  local mark = if p.icon
    then ui.image({ path = `icons/{p.icon}.svg`, width = ICON, height = ICON, fit = "contain" })
    else ui.label({ text = p.short, fontSize = 11, fontWeight = "semibold", color = "on_surface_variant" })
  if not p.badge then
    return mark
  end
  -- Tells apart accounts that share a logo (Claude and Claude work), on its bottom-right corner.
  return ui.row({ align = "center" }, {
    mark,
    overlay(ICON, -1, ICON / 2 - 1, ui.label({ text = p.badge, fontSize = 8, fontWeight = "bold", color = "on_surface" })),
  })
end

local function tooltip(providers)
  local rows = {}
  for _, p in providers do
    local parts = {}
    if p.error then
      table.insert(parts, if p.stale then "stale" else p.error)
    end
    for _, w in p.windows or {} do
      table.insert(parts, usage.summary(w))
    end
    table.insert(rows, { key = p.name, value = table.concat(parts, " · ") })
  end
  return rows
end

local function render()
  local container = if barWidget.isVertical() then ui.column else ui.row
  local providers = if snapshot then snapshot.providers else {}
  local items = {}
  for _, p in providers do
    if not hidden[p.id] then
      local children = { logo(p) }
      for _, pair in p.rings or {} do
        table.insert(children, ringPair(pair))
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
    barWidget.setTooltip(tooltip(providers))
  else
    barWidget.setTooltip("AI usage: loading")
  end
end

noctalia.state.watch("usage", function(value)
  snapshot = value
  render()
end)

function onClick()
  noctalia.togglePanel("fireproof/ai-usage:panel")
end

function onRightClick()
  noctalia.state.set("refresh", noctalia.nowMs())
end

render()
