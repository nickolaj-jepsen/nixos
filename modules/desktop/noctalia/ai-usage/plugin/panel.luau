--!nonstrict
-- Every provider's windows: used share against the elapsed share of the window (the tick),
-- the linear projection to reset, and when it resets or runs out.
--   noctalia msg panel-toggle fireproof/ai-usage:panel

local usage = require("./usage.luau")

local overColor = noctalia.getConfig("over_pace_color")
local snapshot = noctalia.state.get("usage")
local spin = 0

local LABEL, USED, PROJECTION, RESET = 52, 40, 50, 104
local GAP = 8

local function small(text, color, props)
  local node = { text = text, fontSize = 12, color = color or "on_surface_variant" }
  for k, v in props or {} do
    node[k] = v
  end
  return ui.label(node)
end

-- A fixed-width column: a label sizes to its text whatever `width` says.
local function cell(width, child, justify)
  return ui.row({ width = width, align = "center", justify = justify or "start" }, { child })
end

-- Errors run long; the tooltip has what the elided chip doesn't.
local function chip(text, tone)
  return ui.row({ fill = usage.alpha(tone, 0.15), radius = 999, paddingH = 8, paddingV = 2, align = "center", tooltip = text }, {
    small(text, tone, { maxLines = 1, maxWidth = 260 }),
  })
end

local function logo(p)
  if p.icon then
    return ui.image({ path = `icons/{p.icon}.svg`, width = 16, height = 16, fit = "contain" })
  end
  return small(p.short, "on_surface_variant", { fontWeight = "semibold" })
end

-- An error outranks overage: it says the numbers may be wrong.
local function status(p, now)
  if p.error then
    if p.stale then
      return chip(`stale {usage.ago(usage.parseTime(p.fetchedAt), now)}: {p.error}`, overColor)
    end
    return chip(p.error, "error")
  elseif p.overage then
    return chip(p.overage.text, if p.overage.active then overColor else "on_surface_variant")
  end
  return nil
end

local function windowRow(w, now)
  local tone = usage.paceColor(w, overColor)
  local notes = {}
  if w.runsOutAt then
    table.insert(notes, `runs out {usage.when(usage.parseTime(w.runsOutAt), now)} at this pace`)
  end
  if w.detail then
    table.insert(notes, w.detail)
  end

  local rows = {
    ui.row({ gap = GAP, align = "center" }, {
      cell(LABEL, small(w.label, "on_surface")),
      -- Fill = used, tinted once it is trouble; the marker = elapsed share of the window.
      ui.progress({
        progress = math.clamp(w.usedPct / 100, 0, 1),
        marker = math.clamp(w.elapsedPct / 100, 0, 1),
        markerColor = "on_surface/0.6",
        fill = usage.paceColor(w, overColor, "on_surface/0.75"),
        track = "on_surface/0.12",
        height = 6,
        radius = 3,
        flexGrow = 1,
      }),
      cell(USED, small(usage.pct(w.usedPct), "on_surface"), "end"),
      -- Absent early in a window, before the rate means anything.
      cell(PROJECTION, small(if w.projectedPct ~= nil then `→{w.projectedPct}%` else "", if w.pace == "under" then nil else tone)),
      ui.row({ width = RESET, gap = 4, align = "center" }, {
        ui.glyph({ name = "rotate-clockwise", size = 12, color = "on_surface_variant" }),
        small(usage.when(usage.parseTime(w.resetsAt), now)),
      }),
    }),
  }
  if #notes > 0 then
    table.insert(rows, ui.row({ gap = GAP }, {
      ui.box({ width = LABEL }),
      small(table.concat(notes, " · "), if w.runsOutAt then tone else nil, { flexGrow = 1 }),
    }))
  end
  return ui.column({ key = w.label, gap = 2 }, rows)
end

local function card(p, now)
  local header = {
    logo(p),
    ui.label({ text = p.name, fontWeight = "medium", flexGrow = 1 }),
  }
  local chipNode = status(p, now)
  if chipNode then
    table.insert(header, chipNode)
  end
  local children = { ui.row({ gap = GAP, align = "center" }, header) }
  for _, w in p.windows or {} do
    table.insert(children, windowRow(w, now))
  end
  if #(p.windows or {}) == 0 and not p.error then
    table.insert(children, small("No quota windows"))
  end
  return ui.column({ key = p.id, gap = 8, padding = 12, radius = 10, fill = "surface_container" }, children)
end

function onRefreshClicked()
  noctalia.state.set("refresh", noctalia.nowMs())
end

function onCloseClicked()
  panel.close()
end

function render()
  local now = usage.now()
  local refreshing = snapshot ~= nil and snapshot.refreshing

  local header = {
    ui.label({ text = "AI usage", fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
  }
  if snapshot and snapshot.generatedAt then
    table.insert(header, small(`updated {os.date("%H:%M", math.floor(usage.parseTime(snapshot.generatedAt)))}`))
  end
  table.insert(header, ui.button({
    glyph = "refresh",
    variant = "ghost",
    tooltip = "Refresh past the cache",
    enabled = not refreshing,
    rotation = spin,
    onClick = "onRefreshClicked",
  }))
  if noctalia.getSetting("shell.show_close_buttons") ~= false then
    table.insert(header, ui.button({ glyph = "close", variant = "ghost", onClick = "onCloseClicked" }))
  end

  local body = {}
  if snapshot and snapshot.error then
    table.insert(body, ui.row({ gap = GAP, align = "center", padding = 10, radius = 10, fill = "error/0.12" }, {
      ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
      small(snapshot.error, "error", { flexGrow = 1 }),
    }))
  end
  for _, p in if snapshot then snapshot.providers else {} do
    table.insert(body, card(p, now))
  end
  if #body == 0 then
    table.insert(body, small("Loading…"))
  end

  panel.render(ui.column({ gap = 12 }, {
    ui.row({ gap = 4, align = "center" }, header),
    ui.scroll({ flexGrow = 1, gap = 8 }, body),
  }))
  -- Spin the refresh glyph while a fetch runs.
  panel.setNeedsFrameTick(refreshing)
  if not refreshing then
    spin = 0
  end
end

noctalia.state.watch("usage", function(value)
  snapshot = value
  render()
end)

-- Countdowns move on.
noctalia.setUpdateInterval(30000)

function update()
  render()
end

function onFrameTick(deltaMs)
  spin = (spin + tonumber(deltaMs) * 0.36) % 360
  render()
end

function onOpen()
  render()
end
