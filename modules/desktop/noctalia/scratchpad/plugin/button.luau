--!nonstrict
-- One scratchpad's button. The glyph takes the accent while a window of the scratchpad is on
-- screen. A click toggles the scratchpad; umbriel starts its app when it is empty.

local name = noctalia.getConfig("scratchpad")
local label = noctalia.getConfig("label")
local open = false

local function render()
  barWidget.render(ui.glyph({
    name = noctalia.getConfig("glyph"),
    color = if open then "primary" else nil,
  }))
end

-- umbriel sends the whole window list on every change. "reset" is a dropped connection: the
-- list is stale until the next one arrives.
local function onEvent(event, windows)
  local now = false
  if event == "windows" and type(windows) == "table" then
    for _, window in windows do
      if window.scratchpad == name and window.visible == true then
        now = true
        break
      end
    end
  elseif event ~= "reset" then
    return
  end
  if now ~= open then
    open = now
    render()
  end
end

function onClick()
  noctalia.umbriel.action({ action = "scratchpad-toggle", scratchpad = name })
end

barWidget.setTooltip(if label and label ~= "" then label else name)
render()
noctalia.compositor.subscribe({ events = { "windows" } }, onEvent)
