--!nonstrict
-- Runs `ai-usage --json` and publishes it as the `usage` state, so every bar and the panel
-- share one process. Setting the `refresh` state, from any entry, forces a fetch past
-- ai-usage's cache:
--   noctalia msg plugin fireproof/ai-usage:fetch all refresh

local usage = require("./usage.luau")

local command = noctalia.getConfig("command")
local notifyExhausted = noctalia.getConfig("notify_exhausted")

local snapshot = { providers = {}, refreshing = false }
local running = false
local forceQueued = false
-- `<provider>:<window>` keys at 100% on the last fetch; nil until the first, so a limit
-- already reached at login doesn't notify.
local exhausted = nil

local function publish()
  noctalia.state.set("usage", snapshot)
end

local function notifyNewlyExhausted(providers)
  local now = {}
  for _, p in providers do
    for _, w in p.windows or {} do
      if w.pace == "exhausted" then
        local key = `{p.id}:{w.label}`
        now[key] = true
        if exhausted ~= nil and not exhausted[key] and notifyExhausted then
          local refills = usage.clock(usage.parseTime(w.resetsAt), usage.now())
          noctalia.notify(`{p.name}: {w.label} limit reached`, `Refills {refills}.`)
        end
      end
    end
  end
  exhausted = now
end

-- The last non-empty line: Python's traceback ends with the exception.
local function lastLine(text)
  local last = nil
  for line in (text or ""):gmatch("[^\n]+") do
    last = line
  end
  return last
end

local fetch

local function onResult(result)
  running = false
  snapshot.refreshing = false
  if result.exitCode ~= 0 then
    -- ai-usage's own messages already start with its name.
    local why = (lastLine(result.stderr) or ""):gsub("^ai%-usage: ", "")
    why = if why ~= "" then why else `exited with {result.exitCode}`
    snapshot.error = if result.timedOut then "ai-usage timed out" else `ai-usage: {why}`
  else
    local data = noctalia.json.decode(result.stdout)
    if type(data) ~= "table" or type(data.providers) ~= "table" then
      snapshot.error = "ai-usage printed invalid JSON"
    else
      snapshot.providers = data.providers
      snapshot.generatedAt = data.generatedAt
      snapshot.error = nil
      notifyNewlyExhausted(data.providers)
    end
  end
  publish()
  if forceQueued then
    forceQueued = false
    fetch(true)
  end
end

-- A forced fetch asked for while one runs goes after it: that one may still be cached.
function fetch(force)
  if running then
    forceQueued = forceQueued or force
    return
  end
  running = true
  snapshot.refreshing = true
  publish()
  local argv = { command, "--json" }
  if force then
    table.insert(argv, "--refresh")
  end
  -- The default is 5 s, less than ai-usage waits for one slow provider; past it every account is lost.
  if not noctalia.runAsync(argv, onResult, 60000) then
    onResult({ exitCode = -1, stderr = `could not start {command}` })
  end
end

noctalia.state.watch("refresh", function()
  fetch(true)
end)

noctalia.setUpdateInterval(noctalia.getConfig("refresh_seconds") * 1000)

function update()
  fetch(false)
end

-- Windows roll over and pace moves while asleep.
function onResume()
  fetch(false)
end

function onIpc(event)
  if event == "refresh" then
    fetch(true)
  end
end

fetch(false)
