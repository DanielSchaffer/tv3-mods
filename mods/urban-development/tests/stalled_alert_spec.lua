-- Specs for the stalled town alert: the notification type, and the temporary trial script that shows it in game.
local fake = require("fake_game")
local eq, ok = T.eq, T.ok
local TRIAL = "urban_development/stalled_alert_trial.script.tl"   -- TEMPORARY, with its cases below
local ALERT = "trexarming_urban_development::/urban_development/stalled_town.script"
local BELOIT, CERRITO = 11, 12

local function case(name, run)
  fake.case("stalled alert: " .. name, function(g)
    g:addTown(BELOIT, { name = "Beloit" })
    g:addTown(CERRITO, { name = "El Cerrito", x = 900 })
    run(g)
  end)
end

-- The stored alerts of our type, oldest first.
local function alerts(g)
  local out = {}
  for _, id in ipairs(g.notifications.history) do
    local entry = g.notifications.notifications[id]
    if entry.notification.type == ALERT then entry.id = id; out[#out + 1] = entry end
  end
  return out
end

-- What the GUI shows for a stored alert.
local function shown(g, entry)
  return g:load("urban_development/stalled_town.script.tl").useDataState(entry.notification.params, entry.notification.simParams)
end

local function send(g, stalls)
  local list = {}
  for i, stall in ipairs(stalls) do
    list[i] = { entities = { g.modules["::/scripts/entity_util.tl"].makeEntityAndRevision0(stall.town) },
      param = { cause = stall.cause, missing = stall.missing }, compareState = { town = stall.town, cause = stall.cause } }
  end
  g:notificationEvent("updatePersistent", { type = ALERT, entitiesAndParam = list })
end

local function play(s, seconds) for _ = 1, seconds do s:step(1000) end end

case("each cause has its text, and no icon for the town's label", function(g)
  send(g, { { town = BELOIT, cause = "density", missing = { "freight depot", "market" } }, { town = CERRITO, cause = "road" } })
  local first, second = shown(g, alerts(g)[1]), shown(g, alerts(g)[2])
  eq(first.description, "Beloit has stopped growing. Missing: freight depot, market")
  eq(second.description, "El Cerrito has stopped growing. It needs more road to build along")
  eq(first.hudIcon, nil)
  ok(first.icon and first.title and #first.soundOnMount > 0)
end)

case("a click goes to the town and selects it", function(g)
  send(g, { { town = CERRITO, cause = "road" } })
  local data = shown(g, alerts(g)[1])
  eq(data.wouldClick(), true)
  eq(g.selected, nil)
  eq(data.onClick(false), true)
  eq(g.camera.entity, CERRITO)
  eq(g.selected, CERRITO)
end)

case("a removed town's alert keeps its name, ends, and a click does nothing", function(g)
  send(g, { { town = CERRITO, cause = "road" } })
  g:remove(CERRITO)
  g:updateNotifications()
  local entry = alerts(g)[1]
  eq(entry.expired, true)
  eq(shown(g, entry).description, "El Cerrito has stopped growing. It needs more road to build along")
  eq(shown(g, entry).onClick(false), false)
end)

-- ---- TEMPORARY: the trial ----------------------------------------------------------------------------------------

case("trial: in a new game it raises two, changes one without a new alert, and clears both", function(g)
  local s = g:start(TRIAL)
  play(s, 5)
  eq(#alerts(g), 0)
  play(s, 1)
  eq(#alerts(g), 2)
  play(s, 35)
  eq(#alerts(g), 2)
  eq(shown(g, alerts(g)[1]).description, "Beloit has stopped growing. Missing: market")
  eq(alerts(g)[1].expired, false)
  play(s, 35)
  eq(#alerts(g), 2)
  eq(alerts(g)[1].expired, true)
  eq(alerts(g)[2].expired, true)
  ok(g:logged("step 4: clear both alerts"))
  ok(g:logged("#1 Beloit, density (market): cleared; #2 El Cerrito, road: cleared"))
end)

case("trial: a dismissed alert stays dismissed when the other one changes, and the log says so", function(g)
  local s = g:start(TRIAL)
  play(s, 10)
  g:notificationEvent("dismiss", { id = alerts(g)[2].id })
  play(s, 35)
  eq(alerts(g)[2].dismissed, true)
  eq(alerts(g)[2].expired, false)
  ok(g:logged("#1 Beloit, density (freight depot, market): shown; #2 El Cerrito, road: dismissed"))
end)

case("trial: the game's own alert is sent once and ends after 10 s", function(g)
  local s = g:start(TRIAL)
  play(s, 16)
  ok(g:logged("the game's own: shown"))
  play(s, 10)
  g:updateNotifications()
  play(s, 1)
  ok(g:logged("the game's own: cleared"))
  eq(#g:sentOf("add"), 1)
end)

case("trial: a loaded save goes on with the next step and logs what was kept", function(g)
  local before = g:start(TRIAL)
  play(before, 20)
  g.log = {}
  local s = g:start(TRIAL, before.state)
  play(s, 2)
  eq(#g:sentOf("updatePersistent"), 1)
  ok(g:logged("#2 El Cerrito, road: shown"))
  play(s, 20)
  eq(#g:sentOf("updatePersistent"), 2)
end)

case("trial: nothing happens while paused", function(g)
  local s = g:start(TRIAL)
  s:step(1000, 0)
  eq(next(s.state.value), nil)
end)

case("trial: a town removed between steps loses its alert and the other keeps its own", function(g)
  local s = g:start(TRIAL)
  play(s, 20)
  g:remove(BELOIT)
  play(s, 25)
  eq(alerts(g)[1].expired, true)
  eq(alerts(g)[2].expired, false)
end)
