-- TEMPORARY, remove before release: shows the stalled town alert for two towns on a fixed timetable, whether or not a town
-- has stalled, to check in game that the alert works. Runs once per save, from the first unpaused update with this build.
-- Every line it prints starts with "STALL". Times are game time, which is real time at normal speed.
local entity_util = ug_require "::/scripts/entity_util.tl" as EntityUtil
local notification_util = ug_require "::/game_mechanics/notifications/notification_util.tl" as NotificationUtil

local ALERT <const> = "trexarming_urban_development::/urban_development/stalled_town.script"
local GAME_ALERT <const> = "::/game_mechanics/notifications/types/town_rating_warning_nonperistent.script"
local GAME_ALERT_MS <const> = 10000

local function say(text : string, ...: any)
  print("STALL " .. string.format(text, ...))
end

local function send(name : string, param : table)
  api.cmd.sendCommand(api.cmd.makeScriptingSendEventCmd("", "Notifications", name, param))
end

-- The full list of stalled towns: a town that is not in it loses its alert. A removed town has no reference and is left out.
local function sendStalled(towns : {Engine.Entity}, stalls : {StalledTownParam})
  local list : {PersistentNotifications.EntitiesAndParam} = {}
  for i, stall in ipairs(stalls) do
    local ref = entity_util.makeEntityAndRevision0(towns[i])
    if ref then
      list[#list + 1] = { entities = { ref }, param = stall, compareState = { town = towns[i], cause = stall.cause } }
    end
  end
  send("updatePersistent", { type = ALERT, entitiesAndParam = list } as PersistentNotifications as table)
end

local record Step
  at : number        -- ms after the first update
  text : string
  run : function(towns : {Engine.Entity})
end

local STEPS <const> : {Step} = {
  { at = 5000, text = "raise both alerts", run = function(towns : {Engine.Entity})
    sendStalled(towns, { { cause = "density", missing = { "freight depot", "market" } }, { cause = "road" } })
  end },
  { at = 15000, text = "send one of the game's own alerts, for 10 s", run = function(towns : {Engine.Entity})
    local alert : Notification = {
      type = GAME_ALERT,
      params = { entities = { entity_util.makeEntityAndRevision0(towns[1]) }, param = { key = "urban_care" } },
      autoDismissDuration = GAME_ALERT_MS,
    }
    send("add", alert as table)
  end },
  { at = 40000, text = "the first town now misses only a market: same alert, new text", run = function(towns : {Engine.Entity})
    sendStalled(towns, { { cause = "density", missing = { "market" } }, { cause = "road" } })
  end },
  { at = 75000, text = "clear both alerts", run = function(towns : {Engine.Entity})
    sendStalled(towns, {})
  end },
}

local function firstTwoTowns() : {Engine.Entity}
  local towns : {Engine.Entity} = {}
  api.engine.forEachEntityWithComponent(function(e : Engine.Entity)
    if #towns < 2 then towns[#towns + 1] = e end
  end, api.type.ComponentType.TOWN)
  return towns
end

-- What the game has stored for the two alert types, to compare with the screen.
local function stored() : string
  local state = notification_util.externalGetNotificationsState()
  local out : {string} = {}
  for _, id in ipairs(state.history) do
    local entry = state.notifications[id]
    local status = entry.expired and "cleared" or entry.dismissed and "dismissed" or "shown"
    if entry.notification.type == ALERT then
      local stall = (entry.notification.params as StalledTownParams).param
      local name = (entry.notification.simParams as StalledTownSimParams).townName
      local missing = stall.missing and " (" .. table.concat(stall.missing, ", ") .. ")" or ""
      out[#out + 1] = string.format("#%d %s, %s%s: %s", id, name, stall.cause, missing, status)
    elseif entry.notification.type == GAME_ALERT and entry.notification.autoDismissDuration == GAME_ALERT_MS then
      out[#out + 1] = string.format("#%d the game's own: %s", id, status)
    end
  end
  return #out > 0 and table.concat(out, "; ") or "none"
end

-- Empty again after loading a save, so what the save kept is logged once more.
local lastStored : string = ""
local lastSecond : integer = -1

local function logChanges(elapsed : number)
  local second = math.floor(elapsed / 1000)
  if second == lastSecond then return end
  lastSecond = second
  local now = stored()
  if now ~= lastStored then say("%d s, stored: %s", second, now) end
  lastStored = now
end

-- Before the first save the state is an empty table.
local function load(state : GameScriptState<StalledAlertTrialState>, now : number) : StalledAlertTrialState
  local s = state:get()
  if s.done ~= nil then return s end
  s = { startMs = now, done = 0, towns = firstTwoTowns() }
  state:set(s)
  say("trial starts with towns %s", table.concat(s.towns, ", "))
  return s
end

local function runTrial(state : GameScriptState<StalledAlertTrialState>)
  local now = (api.engine.getComponent(api.engine.util.getWorld(), api.type.ComponentType.GAME_TIME) as Engine.Component.GameTime).gameTime
  local s = load(state, now)
  local elapsed = now - s.startMs
  local step = STEPS[s.done + 1]
  if step and elapsed >= step.at then
    s.done = s.done + 1
    state:set(s)               -- before the step, so a step that fails is not repeated
    say("%d s, step %d: %s", math.floor(elapsed / 1000), s.done, step.text)
    step.run(s.towns)
  end
  if s.done > 0 then logChanges(elapsed) end
end

local ret : GameScript<StalledAlertTrialState> = {
  update = function(_userParams : table, state : GameScriptState<StalledAlertTrialState>, dt : number) : any
    if dt == 0.0 then return nil end   -- paused
    local passed, err = pcall(runTrial, state) as (boolean, any)
    if not passed then print("STALL PROBLEM " .. tostring(err)) end
    return nil
  end,
}

return ret
