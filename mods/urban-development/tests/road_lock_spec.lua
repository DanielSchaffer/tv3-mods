-- Specs for locking the country roads around a town (road_lock.tl, run by town_growth.script.tl) in the fake game.
local fake = require("fake_game")
local eq, ok = T.eq, T.ok
local KEY = (ug_require "/urban_development/growth_option.tl").KEY
local SCRIPT = "urban_development/town_growth.script.tl"

-- A town at the origin with one road of each kind; the ids double as node ids.
local function setup(g, saved)
  g:addTown(1, { x = 0, y = 0 })
  g:addSavedScript("trexarming_urban_development::/urban_development/depots.gs", function() return {} end)   -- never saved
  g:addEdge(100, 50, 0, 0, { country = true })
  g:addEdge(101, 0, 900, 0, { country = true })
  g:addEdge(102, 60, 0)                                            -- a town street
  g:addEdge(103, 70, 0, 0, { country = true, locked = true })      -- locked by someone else
  g:addEdge(104, 80, 0, 0, { country = true, owned = true })       -- the player's road
  g:addEdge(105, 90, 0, 0, { country = true, construction = 7 })   -- a construction's road
  g:addEdge(106, 0, 5000, 0, { country = true })                   -- out of reach
  g:addEdge(107, 40, 0, 0, { tram = true })                       -- tram track: a country template
  local w = {}
  function w.option(on) g.modParams.trexarming_urban_development = { [KEY] = on and 1 or 0 } end
  w.option(true)
  w.script = g:start(SCRIPT, saved)
  function w.step(n) for _ = 1, n or 1 do w.script:step(10000) end end
  function w.locked(node) return g:edgeAt(node).roadDevelopmentLocked end
  return w
end

fake.case("roads: taking a town over locks the country roads around it and nothing else", function(g)
  local w = setup(g)
  w.step(3)
  eq(w.locked(100), true); eq(w.locked(101), true)
  eq(w.locked(102), false); eq(w.locked(104), false); eq(w.locked(105), false); eq(w.locked(106), false); eq(w.locked(107), false)
  eq(#g:sentOf("road"), 2)
  ok(g:logged("locked 2 country road sections, 0 others unlocked, 1 player owned"))
end)

fake.case("roads: a section the player unlocks is not locked again", function(g)
  local w = setup(g)
  w.step(3)
  g:changeEdge(100, { roadDevelopmentLocked = false })
  g.entities[1].TOWN.developmentActive = true   -- the town is taken over again
  w.step(4)
  eq(w.locked(100), false)
  eq(#g:sentOf("road"), 2)
  ok(g:logged("locked 0 country road sections, 1 others unlocked"))
end)

fake.case("roads: a section the player unlocks is not locked again after growth control was off", function(g)
  local w = setup(g)
  w.step(3)
  g:changeEdge(100, { roadDevelopmentLocked = false })   -- seen by a visit
  w.step(3)
  g:changeEdge(101, { roadDevelopmentLocked = false })   -- seen only when the control goes off
  w.option(false)
  w.step(2)
  w.option(true)
  w.step(4)
  eq(w.locked(100), false); eq(w.locked(101), false)
  eq(#g:sentOf("road"), 2)
end)

fake.case("roads: a street the player makes a country road later is locked at the next visit", function(g)
  local w = setup(g)
  w.step(4)
  eq(w.locked(102), false)
  g:changeEdge(102, { roadTemplate = "country" })
  w.step(3)
  eq(w.locked(102), true)
  eq(#g:sentOf("road"), 3)
  ok(g:logged("locked 1 country road sections"))
end)

fake.case("roads: a street made a country road under the same id is locked at the next visit", function(g)
  g.keepEdgeIds = true
  local w = setup(g)
  w.step(4)
  g:changeEdge(102, { roadTemplate = "country" })
  w.step(3)
  eq(w.locked(102), true)
  eq(#g:sentOf("road"), 3)
end)

fake.case("roads: a locked section that keeps its id is not counted as unlocked", function(g)
  g.keepEdgeIds = true
  local w = setup(g)
  w.step(9)
  ok(g:logged("locked 0 country road sections, 0 others unlocked"))
  for _, line in ipairs(g.log) do eq(line:match("[1-9]%d* others unlocked"), nil) end
  eq(#g:sentOf("road"), 2)
end)

fake.case("roads: a locked section made a street and a country road again is locked again", function(g)
  local w = setup(g)
  w.step(3)
  g:changeEdge(100, { roadTemplate = "town", roadDevelopmentLocked = false })
  w.step(3)
  g:changeEdge(100, { roadTemplate = "country" })
  w.step(3)
  eq(w.locked(100), true)
end)

fake.case("roads: a visit reads only the segments that changed since the last one", function(g)
  local w = setup(g)
  w.step(6)
  local find, looks = api.res.streetTemplateRep.find, 0
  api.res.streetTemplateRep.find = function(name) looks = looks + 1; return find(name) end
  w.step(3)
  local still = looks
  g:changeEdge(102, { position0 = { x = 61, y = 0 } })
  w.step(3)
  T.eq(looks - still, still + 1)
end)

fake.case("roads: the game refuses a write to the component of a road", function(g)
  setup(g)
  local base = api.engine.getComponent(100, api.type.ComponentType.BASE_EDGE)
  local fine, err = pcall(function() base.roadDevelopmentLocked = true end)
  eq(fine, false)
  ok(err:find("cannot write to read only member 'roadDevelopmentLocked'", 1, true))
end)

fake.case("roads: a lock that fails to be sent is logged and not recorded", function(g)
  g.problemsExpected = true
  local w = setup(g)
  api.cmd.makeWorldBuildProposalCmd = function() error("refused", 0) end
  w.step(3)
  ok(g:logged("locking a country road failed: refused"))
  eq(next(w.script.state.value.roadLocks), nil)
  eq(g.entities[1].TOWN.developmentActive, false)
end)

fake.case("roads: a save that already controls its towns gets the locks", function(g)
  local w = setup(g, { version = 1, towns = { [1] = { confirmedOff = true, landUse = { 1, 2, 3 }, initial = { 10, 10, 10 } } } })
  g.entities[1].TOWN.developmentActive = false
  w.step()
  eq(w.locked(100), true)
end)

fake.case("roads: turning growth control off unlocks only what the mod locked", function(g)
  local w = setup(g)
  w.step(3)
  w.option(false)
  w.step(2)
  eq(w.locked(100), false); eq(w.locked(101), false)
  eq(w.locked(103), true)
  eq(#g:sentOf("road"), 4)
  eq(next(w.script.state.value.roadLocks), nil)
end)

fake.case("roads: after a script error the roads stay locked", function(g)
  g.problemsExpected = true
  local w = setup(g)
  w.step(3)
  g.modules["::/game_mechanics/towns/town_util.tl"].getXpFactor = function() error("getXpFactor failed", 0) end
  g.modules["::/game_mechanics/towns/town_cargo_util.tl"].growthPerTick = 1   -- the top-up is what calls getXpFactor
  w.step(4)
  ok(g:logged("error, towns get their own development back"))
  eq(g.entities[1].TOWN.developmentActive, true)
  eq(w.locked(100), true)
  eq(#g:sentOf("road"), 2)
end)
