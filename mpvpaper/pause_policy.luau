--!nonstrict

local policy = {}
local workspaces = {}
local windows = {}
local overview = false
local onBattery = false
local powerSaver = false
local powerProbePending = false
local nextPowerProbe = 0
local hasBusctl = noctalia.commandExists("busctl")
local hasPowerProfiles = noctalia.commandExists("powerprofilesctl")

local function byId(entries)
  local result = {}
  for _, entry in ipairs(entries) do result[entry.id] = entry end
  return result
end

if noctalia.compositor.name() == "niri" then
  policy.usesNiri = noctalia.compositor.subscribe(nil, function(event, data)
    if event == "reset" then
      workspaces, windows, overview = {}, {}, false
    elseif event == "WorkspacesChanged" then
      workspaces = byId(data.workspaces)
    elseif event == "WorkspaceActivated" then
      local active = workspaces[data.id]
      if active then
        for _, workspace in pairs(workspaces) do
          if workspace.output == active.output then workspace.is_active = workspace.id == active.id end
        end
      end
    elseif event == "WorkspaceActiveWindowChanged" then
      local workspace = workspaces[data.workspace_id]
      if workspace then workspace.active_window_id = data.active_window_id end
    elseif event == "WindowsChanged" then
      windows = byId(data.windows)
    elseif event == "WindowOpenedOrChanged" then
      windows[data.window.id] = data.window
    elseif event == "WindowClosed" then
      windows[data.id] = nil
    elseif event == "WindowLayoutsChanged" then
      for _, change in ipairs(data.changes) do
        local window = windows[change[1]]
        if window then window.layout = change[2] end
      end
    elseif event == "OverviewOpenedOrClosed" then
      overview = data.is_open
    end
  end) ~= nil
end

function policy.coveredOutputs(mode, outputs)
  local covered = {}
  if mode == "off" or overview then return covered end

  for _, output in ipairs(outputs) do
    for _, workspace in pairs(workspaces) do
      if workspace.is_active and workspace.output == output.name then
        local window = windows[workspace.active_window_id]
        local tile = window and not window.is_floating and window.layout and window.layout.tile_size
        if tile then
          -- Niri 26.04 exposes tile geometry but has no maximised-column flag in IPC.
          local fullscreen = tile[1] >= output.width - 2 and tile[2] >= output.height - 2
          local maximised = mode == "max" and tile[1] >= output.width * 0.95
          covered[output.name] = fullscreen or maximised
        end
        break
      end
    end
  end
  return covered
end

function policy.refreshPower()
  nextPowerProbe = 0
end

function policy.pollPower()
  local now = noctalia.nowMs()
  if powerProbePending or now < nextPowerProbe then return end

  local commands = {}
  if hasBusctl and noctalia.getConfig("pause_on_battery") then
    table.insert(commands, "busctl --system --timeout=1s get-property org.freedesktop.UPower /org/freedesktop/UPower org.freedesktop.UPower OnBattery")
  end
  if hasPowerProfiles and noctalia.getConfig("pause_on_power_saver") then
    table.insert(commands, "powerprofilesctl get")
  end
  if #commands == 0 then return end

  nextPowerProbe = now + 3000
  powerProbePending = noctalia.runAsync(table.concat(commands, "\n"), function(result)
    powerProbePending = false
    for line in (result.stdout or ""):gmatch("[^\r\n]+") do
      if line == "b true" or line == "b false" then
        onBattery = line == "b true"
      elseif line:match("^[a-z][a-z-]*$") then
        powerSaver = line == "power-saver"
      end
    end
  end, 2500)
end

function policy.powerPaused()
  return (onBattery and noctalia.getConfig("pause_on_battery"))
    or (powerSaver and noctalia.getConfig("pause_on_power_saver"))
end

return policy
