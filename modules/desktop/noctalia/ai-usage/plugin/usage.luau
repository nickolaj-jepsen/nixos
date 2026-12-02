--!nonstrict
-- What the bar widget and the panel share: ai-usage's ISO times, durations and pace colors.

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
    return `{d}d {h}h`
  elseif h > 0 then
    return `{h}h {m}m`
  end
  return `{m}m`
end

-- A countdown within a day, weekday and time within a week, else the date.
function M.when(t, now)
  if t == nil then
    return ""
  end
  local s = t - now
  if s < 86400 then
    return "in " .. M.duration(s)
  elseif s < 7 * 86400 then
    return os.date("%a %H:%M", math.floor(t))
  end
  return (os.date("%d %b", math.floor(t)):gsub("^0", ""))
end

function M.ago(t, now)
  if t == nil then
    return "never"
  end
  local m = math.floor((now - t) / 60)
  if m < 1 then
    return "just now"
  elseif m < 60 then
    return `{m}m ago`
  elseif m < 24 * 60 then
    return `{m // 60}h ago`
  end
  return `{m // 1440}d ago`
end

-- Neutral while on pace, like the bar's other monitors; color only flags trouble.
function M.paceColor(w, overColor, neutral)
  if w == nil then
    return "on_surface_variant"
  elseif w.pace == "exhausted" then
    return "error"
  elseif w.pace == "over" then
    return overColor
  end
  return neutral or "on_surface"
end

-- `color` at `alpha`: a role token takes the `/alpha` suffix, a hex color an alpha byte.
function M.alpha(color, alpha)
  if color:sub(1, 1) == "#" then
    return color:sub(1, 7) .. string.format("%02x", math.floor(alpha * 255 + 0.5))
  end
  return `{color}/{alpha}`
end

function M.pct(value)
  return `{math.floor(value + 0.5)}%`
end

-- One line per window, for the bar tooltip: `7d 88% → 122%`.
function M.summary(w)
  local text = `{w.label} {M.pct(w.usedPct)}`
  if w.projectedPct ~= nil and w.pace ~= "under" then
    text ..= ` → {w.projectedPct}%`
  end
  return text
end

return M
