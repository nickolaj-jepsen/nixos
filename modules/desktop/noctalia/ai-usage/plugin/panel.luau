--!nonstrict
-- Every account against the three limit lengths: percent left, the even pace (the tick), and
-- when it refills, or runs out once it is over pace. The title says what needs attention.
--   noctalia msg panel-toggle fireproof/ai-usage:panel

local usage = require("./usage.luau")

local overColor = noctalia.getConfig("over_pace_color")
local snapshot = noctalia.state.get("usage")
local spin = 0

-- Fixed, so the columns line up across rows: a label sizes to its text whatever `width` says.
-- They add up to the panel's 600, less its own padding (14 a side) and the scroll's (INSET).
local LOGO, NAME, COLUMN, GAP = 31, 131, 118, 16
-- ui.scroll keeps this much around its content whatever `padding` says; the rest lines up with it.
local INSET = 4
local LINE = 20
local QUIET = "on_surface_variant/0.75"

local function text(value, props)
  local node = { text = value, fontSize = 12, color = "on_surface_variant", maxLines = 1 }
  for k, v in props or {} do
    node[k] = v
  end
  return ui.label(node)
end

local function dot(color, size)
  return ui.box({ width = size, height = size, radius = size / 2, fill = color })
end

local function spacer()
  return ui.box({ flexGrow = 1 })
end

local function logo(p)
  local mark = if p.icon
    then ui.image({ path = `icons/{p.icon}.svg`, width = 16, height = 16, fit = "contain" })
    else text(p.short, { fontWeight = "bold" })
  local children = { mark }
  if p.badge then
    table.insert(children, text(p.badge, { fontSize = 9, fontWeight = "bold", color = "on_surface" }))
  end
  return ui.row({ width = LOGO, height = LINE, align = "center", opacity = if p.error then 0.45 else 1 }, children)
end

local function segment(width, progress, color)
  return ui.progress({
    width = width,
    height = 4,
    radius = 2,
    progress = math.clamp(progress, 0, 1),
    fill = color,
    track = "on_surface/0.14",
  })
end

-- ui.progress has a `marker`, but drawn straight on the fill it is lost on a bright one, so the
-- tick splits the meter and keeps a gap on both sides.
local function meter(progress, color, tick)
  if tick == nil then
    return ui.row({ height = 8, align = "center" }, { segment(COLUMN, progress, color) })
  end
  local room = COLUMN - 6
  local before = math.clamp(math.floor(room * tick + 0.5), 2, room - 2)
  local filled = progress * room
  return ui.row({ height = 8, gap = 2, align = "center" }, {
    segment(before, filled / before, color),
    ui.box({ width = 2, height = 8, radius = 1, fill = "on_surface_variant" }),
    segment(room - before, (filled - before) / (room - before), color),
  })
end

-- `watched` is the account's limit the bar shows, drawn bright once it is in use.
local function limitCell(p, w, watched, now)
  if usage.unused(w) then
    return ui.row({ key = `{p.id}:{w.label}`, width = COLUMN, height = LINE, align = "center", tooltip = usage.describe(p, w, now) }, {
      text("Unused", { color = QUIET }),
      spacer(),
      text(usage.clock(usage.parseTime(w.resetsAt), now), { color = QUIET }),
    })
  end
  local trouble = w.pace ~= "under" and not p.error
  local bright = trouble or (watched and not p.error)
  local left = usage.left(w)
  local when = usage.clock(usage.parseTime(w.resetsAt), now)
  if trouble then
    -- One unit: "empty in 4h 12m" is wider than the column. The tooltip has the exact time.
    local span = usage.countdown((usage.changesAt(w) or now) - now)
    when = if w.pace == "exhausted" then `back in {span}` else `empty in {span}`
  end
  local empty = w.pace == "exhausted"
  local neutral = if bright then "on_surface" else "on_surface/0.55"
  local color = if p.error then "on_surface/0.35" else usage.paceColor(w, overColor, neutral)
  -- The even pace says nothing about old numbers or an empty limit.
  local tick = if p.error or empty then nil else 1 - w.elapsedPct / 100
  return ui.column({ key = `{p.id}:{w.label}`, width = COLUMN, gap = 3, tooltip = usage.describe(p, w, now) }, {
    ui.row({ height = LINE, align = "center" }, {
      text(usage.pct(left), {
        fontSize = 15,
        fontWeight = if bright then "semibold" else "medium",
        color = if bright then "on_surface" else "on_surface_variant",
      }),
      spacer(),
      text(when, { color = if trouble then "on_surface" else "on_surface_variant" }),
    }),
    meter(if empty then 1 else left / 100, color, tick),
  })
end

local function emptyCell(p, slot)
  local why = p.absent and p.absent[slot]
  local mark = if why == "none"
    then ui.glyph({ name = "infinity", size = 16, color = "on_surface_variant/0.45" })
    else text(if why == "idle" then "Unused" else "Not reported", { color = QUIET })
  return ui.row({ width = COLUMN, height = LINE, align = "center", tooltip = usage.describeAbsent(p, slot, why) }, { mark })
end

-- Money and failures, under the name.
local function noteLine(note)
  local children = {}
  if note.warn then
    table.insert(children, dot(overColor, 6))
  end
  table.insert(
    children,
    text(note.text, { maxWidth = NAME - 11, color = if note.warn then "on_surface" else "on_surface_variant" })
  )
  return ui.row({ gap = 5, align = "center", tooltip = note.detail }, children)
end

local function cells(p, scope, watched, now)
  local bySlot = {}
  for _, w in p.windows or {} do
    if w.slot ~= nil and w.scope == scope then
      bySlot[w.slot] = w
    end
  end
  local row = {}
  for _, slot in usage.slots do
    local w = bySlot[slot.id]
    if w then
      table.insert(row, limitCell(p, w, w == watched, now))
    elseif scope == nil then
      table.insert(row, emptyCell(p, slot.id))
    else
      table.insert(row, ui.box({ width = COLUMN }))
    end
  end
  return row
end

local function account(p, now)
  local names = { ui.row({ height = LINE, align = "center" }, {
    text(p.name, {
      fontSize = 13,
      fontWeight = "semibold",
      color = if p.error then "on_surface_variant" else "on_surface",
      maxWidth = NAME,
    }),
  }) }
  if p.stale then
    local from = usage.clock(usage.parseTime(p.fetchedAt), now)
    table.insert(names, noteLine({ text = `From {from}, retrying`, detail = p.error, warn = true }))
  elseif not p.error then
    for _, note in p.notes or {} do
      table.insert(names, noteLine(note))
    end
  end

  local row = { ui.row({ width = LOGO + NAME }, { logo(p), ui.column({ width = NAME }, names) }) }
  if p.error and not p.stale then
    local why = p.error:sub(1, 1):upper() .. p.error:sub(2)
    table.insert(row, ui.row({ gap = 6, height = LINE, align = "center", tooltip = why }, {
      dot(overColor, 6),
      text(why, { color = "on_surface", maxWidth = 3 * COLUMN + 2 * GAP - 12 }),
    }))
    return { ui.row({ key = p.id, gap = GAP, align = "start" }, row) }
  end

  local watched = usage.watch(p)
  for _, cell in cells(p, nil, watched, now) do
    table.insert(row, cell)
  end
  local rows = { ui.row({ key = p.id, gap = GAP, align = "start" }, row) }

  -- A limit on one model gets a line of its own under the plan's.
  local seen = {}
  for _, w in p.windows or {} do
    if w.slot ~= nil and w.scope ~= nil and not seen[w.scope] then
      seen[w.scope] = true
      local scoped = {
        ui.row({ width = LOGO + NAME, height = LINE, align = "center" }, {
          ui.box({ width = LOGO }),
          text(w.scope, { color = "on_surface" }),
        }),
      }
      for _, cell in cells(p, w.scope, watched, now) do
        table.insert(scoped, cell)
      end
      table.insert(rows, ui.row({ key = `{p.id}:{w.scope}`, gap = GAP, align = "start" }, scoped))
    end
  end
  return rows
end

local function divider()
  return ui.box({ height = 1, fill = "on_surface/0.1" })
end

function onRefreshClicked()
  noctalia.state.set("refresh", noctalia.nowMs())
end

function onCloseClicked()
  panel.close()
end

-- `rotation` on a button turns its hover background too, so a bare glyph spins in its place.
local function refreshButton(refreshing)
  if refreshing then
    return ui.row({ key = "refreshing", width = 32, height = 32, align = "center", justify = "center" }, {
      ui.glyph({ name = "refresh", size = 14, color = "on_surface_variant", rotation = spin }),
    })
  end
  return ui.button({
    key = "refresh",
    glyph = "refresh",
    variant = "ghost",
    tooltip = "Refresh past the cache",
    onClick = "onRefreshClicked",
  })
end

local function header(title, sub, tone, refreshing)
  local heading = { ui.label({ text = title, fontSize = 16, fontWeight = "semibold", color = "on_surface" }) }
  if tone then
    table.insert(heading, 1, dot(if tone == "exhausted" then "error" else overColor, 8))
  end
  local lines = { ui.row({ gap = 8, align = "center" }, heading) }
  if sub ~= "" then
    table.insert(lines, text(sub, { maxWidth = 400 }))
  end
  local row = { ui.column({ gap = 2, flexGrow = 1 }, lines) }
  if snapshot and snapshot.generatedAt then
    table.insert(row, text(`Updated {usage.clock(usage.parseTime(snapshot.generatedAt), usage.now())}`, { color = QUIET }))
  end
  table.insert(row, refreshButton(refreshing))
  if noctalia.getSetting("shell.show_close_buttons") ~= false then
    table.insert(row, ui.button({ glyph = "close", variant = "ghost", onClick = "onCloseClicked" }))
  end
  return ui.row({ gap = 4, paddingH = INSET, align = "center" }, row)
end

function render()
  local now = usage.now()
  local refreshing = snapshot ~= nil and snapshot.refreshing
  local providers = if snapshot then snapshot.providers else {}

  local title, sub, tone = "AI usage", "Loading…", nil
  if snapshot and snapshot.error then
    title, sub, tone = "AI usage could not be read", snapshot.error, "exhausted"
  elseif #providers > 0 then
    title, sub, tone = usage.headline(providers, now)
  end

  local body = { header(title, sub, tone, refreshing) }
  if #providers > 0 then
    local titles = { ui.box({ width = LOGO + NAME }) }
    for _, slot in usage.slots do
      table.insert(titles, ui.row({ width = COLUMN }, { text(slot.title, { fontWeight = "medium" }) }))
    end
    local rows = { ui.row({ gap = GAP }, titles) }
    for _, p in providers do
      table.insert(rows, divider())
      for _, row in account(p, now) do
        table.insert(rows, row)
      end
    end
    -- Faded when ai-usage itself failed: these are the numbers from before.
    local opacity = if snapshot.error then 0.5 else 1
    table.insert(body, ui.scroll({ flexGrow = 1, gap = 11, opacity = opacity }, rows))
  end
  panel.render(ui.column({ gap = 11 }, body))

  -- Spin the refresh glyph while a fetch runs.
  panel.setNeedsFrameTick(refreshing)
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
