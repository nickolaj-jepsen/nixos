-- Quit an app when its last window closes, as on Linux. `keep` (bundle id -> true)
-- is prepended by default.nix. Every doubt resolves to leaving the app running.
local ax = require("hs.axuielement")

local SETTLE = 1.5 -- let a replacement window appear (a project window following a launcher)
local STARTUP = 20 -- a splash screen closing is not the user closing the app

-- `touch ~/.config/hammerspoon/debug` logs every decision, not only the quits.
local debugging = hs.fs.attributes(hs.configdir .. "/debug") ~= nil
local logPath = os.getenv("HOME") .. "/Library/Logs/hammerspoon-quit.log"
local function log(...)
  local file = io.open(logPath, "a")
  if not file then return end
  file:write(os.date("%Y-%m-%d %H:%M:%S "), string.format(...), "\n")
  file:close()
end
local function debug(...)
  if debugging then log(...) end
end

-- Global, or the garbage collector stops the observers.
quitWatch = { apps = {} }

-- nil means the app did not answer. Minimised and hidden windows are listed, but ones
-- on a Space that isn't showing are not, so each app's windows are remembered as seen.
local function listed(app)
  local element = ax.applicationElement(app)
  local list = element and element:attributeValue("AXWindows")
  return type(list) == "table" and list or nil
end

local function remember(entry, window)
  for _, known in ipairs(entry.windows) do
    if known == window then return end
  end
  table.insert(entry.windows, window)
  pcall(function() entry.observer:addWatcher(window, "AXUIElementDestroyed") end)
end

-- Remembers what is listed now, forgets what is gone, and returns how many are open.
local function survey(entry)
  local list = listed(entry.app)
  for _, window in ipairs(list or {}) do remember(entry, window) end
  local open = {}
  for _, window in ipairs(entry.windows) do
    if window:isValid() ~= false then table.insert(open, window) end
  end
  entry.windows = open
  return list and #open or nil
end

-- An app already running at start can have windows on Spaces not shown since, so it
-- is left alone until each of those has been shown or removed.
local unseen = {}
local function seeSpaces()
  local left = {}
  for _, spaces in pairs(hs.spaces.allSpaces() or {}) do
    for _, space in ipairs(spaces) do left[space] = unseen[space] end
  end
  for _, space in pairs(hs.spaces.activeSpaces() or {}) do left[space] = nil end
  unseen = left
end

local function check(pid)
  local entry = quitWatch.apps[pid]
  if not entry or not entry.app:isRunning() then return end
  local open = survey(entry)
  local unsure = entry.started == 0 and next(unseen) ~= nil
  debug("check %s: windows=%s unsure=%s", entry.id, open or "unknown", tostring(unsure))
  if open == 0 and not unsure then
    log("quit %s", entry.id)
    entry.app:kill() -- a normal quit: the app can still ask about unsaved work
  end
end

local function schedule(pid)
  local entry = quitWatch.apps[pid]
  if not entry then return end
  if entry.timer then entry.timer:stop() end
  local wait = math.max(SETTLE, entry.started + STARTUP - hs.timer.secondsSinceEpoch())
  entry.timer = hs.timer.doAfter(wait, function() check(pid) end)
end

local function unwatch(pid)
  local entry = quitWatch.apps[pid]
  if not entry then return end
  if entry.timer then entry.timer:stop() end
  pcall(function() entry.observer:stop() end)
  quitWatch.apps[pid] = nil
end

local function watch(app, started)
  local pid, id = app:pid(), app:bundleID()
  -- kind 1 is an ordinary Dock app; menu bar apps have no windows to begin with.
  if not id or keep[id] or app:kind() ~= 1 or quitWatch.apps[pid] then return end
  local ok, observer = pcall(ax.observer.new, pid)
  if not ok then return end
  local entry = { app = app, id = id, observer = observer, started = started, windows = {} }
  quitWatch.apps[pid] = entry
  observer:callback(function(_, element, event)
    debug("event %s: %s", id, event)
    if event == "AXWindowCreated" then
      remember(entry, element)
    else
      schedule(pid)
    end
  end)
  pcall(function() observer:addWatcher(ax.applicationElement(app), "AXWindowCreated") end)
  survey(entry)
  observer:start()
  debug("watching %s", id)
end

local function start()
  for _, spaces in pairs(hs.spaces.allSpaces() or {}) do
    for _, space in ipairs(spaces) do unseen[space] = true end
  end
  seeSpaces()
  for _, app in ipairs(hs.application.runningApplications()) do watch(app, 0) end
  quitWatch.launches = hs.application.watcher.new(function(_, event, app)
    if event == hs.application.watcher.launched then
      watch(app, hs.timer.secondsSinceEpoch())
    elseif event == hs.application.watcher.terminated then
      unwatch(app:pid())
    end
  end)
  quitWatch.launches:start()
  quitWatch.spaces = hs.spaces.watcher.new(function()
    seeSpaces()
    for _, entry in pairs(quitWatch.apps) do survey(entry) end
  end)
  quitWatch.spaces:start()
  log("started, accessibility granted")
end

-- Asks once for Accessibility, then waits for the grant.
if hs.accessibilityState(true) then
  start()
else
  log("waiting for Accessibility")
  quitWatch.grant = hs.timer.waitUntil(hs.accessibilityState, start, 2)
end
