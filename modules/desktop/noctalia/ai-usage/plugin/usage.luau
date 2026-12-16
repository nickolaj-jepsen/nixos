--!nonstrict
-- What the bar widget and the panel share: ai-usage's ISO times, durations, pace colors, and
-- which limit is the one to watch. Nothing here draws.

local M = {}

-- Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's days_from_civil).
local function daysFromCivil(y, m, d)
  y = if m <= 2 then y - 1 else y
  local era = y // 400
  local yoe = y - era * 400
  local doy = (153 * ((m + 9) % 12) + 2) // 5 + d - 1
  local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
  return era * 146097 + doe - 719468
end

-- Unix seconds for ai-usage's `2026-12-04T22:00:00.228511+00:00`, or nil.
function M.parseTime(iso)
  if type(iso) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, s, rest = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(.*)$")
  if not y then
    return nil
  end
  local t = daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
    + tonumber(h) * 3600
    + tonumber(mi) * 60
    + tonumber(s)
  local sign, oh, om = rest:match("([%+%-])(%d%d):?(%d%d)$")
  if sign then
    local offset = tonumber(oh) * 3600 + tonumber(om) * 60
    t -= if sign == "+" then offset else -offset
  end
  return t
end

function M.now()
  return noctalia.nowMs() / 1000
end

function M.duration(seconds)
  seconds = math.max(0, math.floor(seconds))
  local d, h, m = seconds // 86400, seconds % 86400 // 3600, seconds % 3600 // 60
  if d > 0 then
    return if h > 0 then `{d}d {h}h` else `{d}d`
  elseif h > 0 then
    return if m > 0 then `{h}h {m}m` else `{h}h`
  end
  return `{m}m`
end

-- The time within a day, weekday and time within a week, else the date.
function M.clock(t, now)
  if t == nil then
    return ""
  end
  -- To the nearest minute: Anthropic's resets come as 07:59:59.9.
  local minute = math.floor(t + 30)
  if t - now < 86400 then
    return os.date("%H:%M", minute)
  elseif t - now < 7 * 86400 then
    return os.date("%a %H:%M", minute)
  end
  return (os.date("%d %b", minute):gsub("^0", ""))
end

-- For a sentence: `at 03:40`, else the clock as it is.
local function at(t, now)
  return if t and t - now < 86400 then `at {M.clock(t, now)}` else M.clock(t, now)
end

-- A countdown for tight places, three characters at most: `53m`, `32h`, `2d`.
function M.countdown(seconds)
  seconds = math.max(0, seconds)
  if seconds < 3600 then
    return `{seconds // 60}m`
  elseif seconds < 48 * 3600 then
    return `{seconds // 3600}h`
  end
  return `{seconds // 86400}d`
end

-- The columns, in order. `window.slot` and the keys of `provider.absent` are these ids.
M.slots = {
  { id = "5h", title = "5 hours" },
  { id = "7d", title = "7 days" },
  { id = "30d", title = "30 days" },
}

local slotTitle = {}
for _, slot in M.slots do
  slotTitle[slot.id] = slot.title
end

-- Why a column is empty, as ai-usage's `absent` says it, after "Codex, 5 hours".
local absentText = { none = "No limit", idle = "Unused, starts on first use", unreported = "Not reported" }

-- Neutral while on pace, like the bar's other monitors; color only flags trouble.
function M.paceColor(w, overColor, neutral)
  if w.pace == "exhausted" then
    return "error"
  elseif w.pace == "over" then
    return overColor
  end
  return neutral
end

function M.left(w)
  return math.clamp(100 - w.usedPct, 0, 100)
end

-- Nothing used, or too little to show. Said in words: a full meter reads as a placeholder.
function M.unused(w)
  return w.pace == "under" and w.usedPct < 0.5
end

-- "Claude", or "Claude Opus" for a limit on one model.
function M.name(p, w)
  return if w and w.scope then `{p.name} {w.scope}` else p.name
end

-- When a limit in trouble changes: an empty one refills, one over pace runs out.
function M.changesAt(w)
  return M.parseTime(if w.pace == "exhausted" then w.resetsAt else w.runsOutAt)
end

-- The limit that decides whether an account can be used: an empty one, the last to refill
-- first, then the one that runs out soonest, then the one with the least left. `scoped` looks
-- at the limits on one model instead: the account still works with the others.
function M.watch(p, scoped)
  local best, bestRank, bestKey
  for _, w in p.windows or {} do
    -- No slot: money that renews, not a limit.
    if w.slot ~= nil and (w.scope ~= nil) == (scoped == true) then
      local rank, key = 3, M.left(w)
      if w.pace == "exhausted" then
        rank, key = 1, -(M.changesAt(w) or 0)
      elseif w.pace == "over" then
        rank, key = 2, M.changesAt(w) or 0
      end
      if best == nil or rank < bestRank or (rank == bestRank and key < bestKey) then
        best, bestRank, bestKey = w, rank, key
      end
    end
  end
  return best
end

-- The one account to speak up for, and its limit: whichever runs out soonest, as that can
-- still be acted on, else whichever empty one refills first. Old numbers never qualify.
function M.alert(providers, hidden, scoped)
  local found, limit, rank, at
  for _, p in providers do
    local w = if p.error or (hidden and hidden[p.id]) then nil else M.watch(p, scoped)
    if w and w.pace ~= "under" then
      local r, t = if w.pace == "over" then 1 else 2, M.changesAt(w) or math.huge
      if found == nil or r < rank or (r == rank and t < at) then
        found, limit, rank, at = p, w, r, t
      end
    end
  end
  return found, limit
end

function M.describeAbsent(p, slot, why)
  return `{p.name}, {slotTitle[slot]}\n{absentText[why] or absentText.unreported}`
end

-- The limit, what is used, where it is heading, and the even pace the meter's tick marks.
function M.describe(p, w, now)
  local resets = at(M.parseTime(w.resetsAt), now)
  local title = `{M.name(p, w)}, {slotTitle[w.slot]}`
  if M.unused(w) then
    return `{title}\nLess than 1% used\nRefills {resets}`
  end
  local lines = { title, w.detail or `{M.pct(w.usedPct)} used` }
  if w.pace == "exhausted" then
    table.insert(lines, `Refills {resets}`)
  elseif w.pace == "over" then
    table.insert(lines, `Runs out {at(M.parseTime(w.runsOutAt), now)}, refills {resets}`)
  elseif w.projectedPct ~= nil then
    table.insert(lines, `On pace for {w.projectedPct}% by {M.clock(M.parseTime(w.resetsAt), now)}`)
  else
    table.insert(lines, `Refills {resets}`)
  end
  if w.pace ~= "exhausted" and not p.error then
    table.insert(lines, `Even pace: {M.pct(100 - w.elapsedPct)} left`)
  end
  return table.concat(lines, "\n")
end

-- The limit after its account's name in the bar's tooltip: `5h empty 00:52`.
function M.summary(w, now)
  if w.pace == "exhausted" then
    return `{w.slot} back {M.clock(M.parseTime(w.resetsAt), now)}`
  elseif w.pace == "over" then
    return `{w.slot} empty {M.clock(M.parseTime(w.runsOutAt), now)}`
  end
  return if M.unused(w) then "unused" else `{w.slot} {M.pct(M.left(w))} left`
end

-- The panel's title, the line under it ("": none), and the pace the title's dot stands for (nil: none).
function M.headline(providers, now)
  local p, w = M.alert(providers)
  if not p then
    p, w = M.alert(providers, nil, true)
  end
  if p then
    local slot = slotTitle[w.slot]
    local resets = at(M.parseTime(w.resetsAt), now)
    local left = M.duration((M.changesAt(w) or now) - now)
    if w.pace == "exhausted" then
      local sub = `Its {slot} are used up and refill {resets}.`
      return `{M.name(p, w)} is back in {left}`, if w.scope then `{sub} Other models still work.` else sub, w.pace
    end
    local sub = `Its {slot} refill {resets}.`
    if w.scope then
      sub ..= " Other models are not affected."
    elseif p.extraSpent then
      sub ..= " Extra usage is spent, so it stops until then."
    end
    return `{M.name(p, w)} runs out in {left}`, sub, w.pace
  end

  local failed = {}
  for _, q in providers do
    if q.error then
      table.insert(failed, q.name)
    end
  end
  if #failed > 0 then
    local who = if #failed == 1 then failed[1] else `{#failed} accounts`
    return `{who} could not be checked`, if #failed < #providers then "The rest are on pace" else "", "over"
  end

  return "All limits on pace", "", nil
end

function M.pct(value)
  return `{math.floor(value + 0.5)}%`
end

return M
