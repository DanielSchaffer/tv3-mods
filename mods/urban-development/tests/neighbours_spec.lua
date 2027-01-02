-- Specs for the neighbour rule (neighbours.tl): what is typical nearby, which buildings may rise, and where a request goes; then
-- the rule through the real growth script in the fake game.
local test, eq, ok = T.test, T.eq, T.ok
local fake = require("fake_game")
local neighbours = ug_require "/urban_development/neighbours.tl"
local config = ug_require "/urban_development/growth_config.tl"
local KEY = (ug_require "/urban_development/growth_option.tl").KEY

-- Buildings in a row 10 m apart, given as { level, type } (homes when left out), and their levels.
local function row(list)
  local sites = {}
  for k, b in ipairs(list) do sites[k] = { x = k * 10, y = 0, type = b[2] or 1 } end
  return sites, function(k) return list[k][1] end
end
local function typical(list, k, radius)
  local sites, levelOf = row(list)
  return neighbours.typical(sites, levelOf, k, radius or 1000)
end
local function steer(list, x, kind, rand)
  local sites, levelOf = row(list)
  return neighbours.steer(sites, levelOf, x, 0, kind or 1, 40, 1000, rand or function() return 0 end)
end

test("neighbours: typical is the lower middle level of the others in the radius, 1 with none", function()
  eq(typical({ { 4 } }, 1), 1)
  eq(typical({ { 4 }, { 1 }, { 2 }, { 3 } }, 1), 2, "the building itself does not count")
  eq(typical({ { 4 }, { 1 }, { 2 } }, 1), 1, "the lower of two middles")
  eq(typical({ { 1 }, { 3 }, { 4 }, { 4 }, { 4 } }, 1, 10), 3, "only the one 10 m away")
end)

test("neighbours: a building may rise to one level above typical", function()
  local function may(level, around)
    local sites, levelOf = row({ { level }, { around }, { around }, { around } })
    return neighbours.mayRise(sites, levelOf, 1, 1000)
  end
  ok(may(1, 1)); ok(not may(2, 1)); ok(not may(4, 1))
  ok(may(2, 2)); ok(not may(3, 2)); ok(may(3, 3))
  ok(not may(4, 2)); ok(may(4, 3), "more capacity at the top level is no higher")
end)

test("neighbours: a request stays where it is when every building in reach may rise", function()
  local may, target, moved = steer({ { 1 }, { 1 }, { 1 } }, 21)
  eq(may, true); eq(target, 2); eq(moved, false)
  may, target, moved = steer({ { 1 } }, 500)
  eq(may, true); eq(target, nil, "nothing in reach"); eq(moved, false)
end)

test("neighbours: beside a tall building the request goes to a lowest one of its type, drawn among equals", function()
  local list = { { 1, 2 }, { 3 }, { 1 }, { 1 } }
  local may, target, moved = steer(list, 20)
  eq(may, true); eq(target, 3, "not the shop"); eq(moved, true)
  local _, other = steer(list, 20, 1, function() return 0.99 end)
  eq(other, 4)
end)

test("neighbours: refused when no building of its type in reach may rise", function()
  local may = steer({ { 2 }, { 1, 2 }, { 1, 2 } }, 10)
  eq(may, false)
end)

test("neighbours: towers are the buildings more than one level above typical", function()
  local sites, levelOf = row({ { 1 }, { 1 }, { 1 }, { 2 }, { 3 }, { 4 } })
  eq(neighbours.countTowers(sites, levelOf, 1000), 2)
end)

-- ---- through the growth script ---------------------------------------------------------------------------------

-- A town short of homes, with one road segment at each x in `roads`, and `homes` as { x, level }.
local function town(g, roads, homes, change)
  g.modParams.trexarming_urban_development = { [KEY] = 1 }
  g:addTown(1, { name = "El Cerrito", active = false })
  for i, x in ipairs(roads) do g:addEdge(200 + i, x, 10) end
  for i, h in ipairs(homes) do g:addBuilding(300 + i, { town = 1, x = h[1], y = 0, type = 0, level = h[2] }) end
  g:addSavedScript("trexarming_urban_development::/urban_development/depots.gs", function() return {} end)
  local target = (change or {}).landUse or { 11, 5, 5 }
  local s = g:start("urban_development/town_growth.script.tl", { version = 1, usageMs = 1e9, stops = (change or {}).stops or {}, towns = { [1] = {
    landUse = target, initial = target, takenAtMs = 0, confirmedOff = true, lastMs = 0, lastLogMs = 1e9 } } })
  s:step(10000)
  return s.state.value.towns[1], g:sentOf("develop")
end

fake.case("neighbours wiring: a small town's tall home sends the request to the low home beside it", function(g)
  local entry, sent = town(g, { 20 }, { { 20, 2 }, { 40, 1 } })
  eq(#sent, 1); eq(sent[1].x, 40); eq(sent[1].y, 0); eq(sent[1].upgrades, true)
  eq(entry.aimed, 1); eq(entry.refused, 0)
  ok(g:logged("TTALL AIMED El Cerrito at the L1 building at (40,0) instead of (20,10)"))
end)

fake.case("neighbours wiring: a refused site is replaced by another in the same visit", function(g)
  -- Alone at 0 is a level 2 home; the low one is out of its reach.
  for seed = 1, 20 do
    local world = fake.new()
    math.randomseed(seed)
    local entry, sent = town(world, { 0, 400 }, { { 0, 2 }, { 400, 1 } })
    world:restore()
    for _, c in ipairs(sent) do eq(c.x, 400); eq(c.upgrades, true) end
    eq(#sent, 1)
    eq(entry.held, 0)
  end
end)

fake.case("neighbours wiring: with every site refused the calls still go out without upgrades, and are not a stall or a missing need", function(g)
  -- 120 buildings, so the density rule is on: its needs for the tall home (a stop, shops) are not there.
  local homes = { { 0, 3 } }
  for i = 1, 119 do homes[#homes + 1] = { 9000 + i, 1 } end
  local entry, sent = town(g, { 0 }, homes, { landUse = { 20, 5, 5 } })
  eq(#sent, 1); eq(sent[1].upgrades, false)
  eq(entry.refused, 1); eq(entry.held, 0, "not the density rule's"); eq(entry.pendingHeld, 1)
  eq(entry.heldPlaces, "")
  ok(g:logged("TTALL REFUSED El Cerrito at (0,10)"))
  ok(g:logged("TTALL TOWN El Cerrito: buildings L1=119 L2=0 L3=1 L4=0; 1 more than one level above typical; so far 1 sites refused, 0 requests aimed lower"))
end)

fake.case("neighbours wiring: one visit does not ask twice for the same building", function(g)
  local _, sent = town(g, { 0, 5 }, { { 0, 1 } }, { landUse = { 40, 5, 5 } })
  local raising = 0
  for _, c in ipairs(sent) do if c.upgrades then raising = raising + 1 end end
  eq(#sent, 2); eq(raising, 1)
end)

fake.case("neighbours wiring: a tall home's needs do not hold back the low homes beside it", function(g)
  -- 120 buildings, so the density rule is on; there is a stop but there are no shops.
  local homes = { { 20, 2 }, { 0, 1 }, { 10, 1 }, { 30, 1 }, { 40, 1 }, { 50, 1 } }
  for i = 1, 114 do homes[#homes + 1] = { 9000 + i, 1 } end
  local stop = { x = 20, y = 10, working = true, room = 1, share = 0, classifiedMs = 0, sampledMs = 0 }
  local entry, sent = town(g, { 20 }, homes, { landUse = { 11, 5, 5 }, stops = { [50] = stop } })
  ok(#sent > 0)
  for _, c in ipairs(sent) do eq(c.upgrades, true); ok(c.x ~= 20, "sent to a low home") end
  ok(entry.aimed > 0); eq(entry.held, 0); eq(entry.heldPlaces, "")
end)

test("neighbours: the radius reaches beyond what a request can hit", function()
  ok(config.NEIGHBOUR_METRES > config.DENSITY_REACH_METRES)
end)
