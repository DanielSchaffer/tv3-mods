-- THROWAWAY (branch road-lock-test), ENGINE: tries the ways to lock a country road in a new game and logs "ROADTEST" lines.
-- The commands go out from handleEvent, because a command callback is refused in update.
local option = ug_require "trexarming_urban_development::/urban_development/growth_option.tl" as TownControlOption
local timing = ug_require "trexarming_urban_development::/urban_development/timing.tl" as TownTiming
local entity_util = ug_require "::/scripts/entity_util.tl" as EntityUtil

local EVENT <const> = "UrbanDevelopment_RoadTest"
local CHECK_MS <const> = 3000        -- from sending a command to reading its result
local SCAN_MS <const> = 3000
local ROUND_MS <const> = 4000        -- one game day
local ROUNDS <const> = 14
local STREETS_FROM <const> = 9       -- from this round the calls may develop streets, if no unlocked section changed yet
local SETTLE_MS <const> = 12000
local HAND_MS <const> = 180000       -- how long to wait for a conversion by hand after the growth part
local MAX_TOWNS <const> = 5
local NEAR <const> = 150

local record Job
  name : string
  way : string       -- "way1", "way2" or "plain"
  key : string       -- the section's two nodes
  want : boolean     -- the lock it should have afterwards
  edge : Engine.Entity
  template : string
  owner : string
  revision : string
  money : number
  made : boolean
  err : string
  callback : string
  ms : number
end

local record Event
  cursor : integer
end

local record Site
  town : Engine.Entity
  key : string
  x : number
  y : number
  locked : boolean
  template : string
  initial : {integer}
  buildings : integer
end

local record State
  phase : string
  nextAt : number
  scanAt : number
  waitUntil : number
  jobs : {Job}
  cursor : integer
  waiting : boolean
  way : string        -- a way that passed
  sites : {Site}
  round : integer
  logged : {string : boolean}
  news : integer
  byHand : boolean
end

local record Cloneable
  clone : function(any) : any
end

-- In the game but not in its declarations: another mod (deadeye, mod.io 6437728) makes its node configs with it.
local record UndeclaredTypes
  record NodeConfig
    new : function() : Engine.Component.BaseNodeConfig
  end
  BaseNodeConfig : NodeConfig
end

local record Seen
  country : boolean
  locked : boolean
  template : string
end

local record Section
  edge : Engine.Entity
  key : string
  x : number
  y : number
  locked : boolean
  configs : integer
  dist : number
end

local NEXT <const> : {string : string} = { lock = "grow", grow = "report", report = "wait", wait = "done" }

-- A cache, one per Lua copy: what each section was at this copy's last scan. State.logged keeps copies from repeating a line.
local seen : {string : Seen} = nil

local function say(text : string) print("ROADTEST " .. text) end

local function gameMs() : number
  return (api.engine.getComponent(api.engine.util.getWorld(), api.type.ComponentType.GAME_TIME) as Engine.Component.GameTime).gameTime
end

local function baseOf(edge : Engine.Entity) : Engine.Component.BaseEdge
  return api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE) as Engine.Component.BaseEdge
end

local function keyOf(base : Engine.Component.BaseEdge) : string
  local a, b = base.node0 as integer, base.node1 as integer
  return string.format("%d:%d", math.min(a, b), math.max(a, b))
end

local function short(template : string) : string return (template:match("([^/]+)%.street_template") or template) end

local function templateOf(name : string) : StreetTemplate
  return api.res.streetTemplateRep.get(api.res.streetTemplateRep.find(name))
end

local function ownerOf(edge : Engine.Entity) : string
  local owned = api.engine.getComponent(edge, api.type.ComponentType.PLAYER_OWNED) as Engine.Component.PlayerOwned
  return owned is nil and "none" or string.format("%d", owned.player as integer)
end

local function revisionOf(edge : Engine.Entity) : string
  local num = api.engine.getRevision(edge).num
  return string.format("%d.%d.%d", num[1], num[2], num[3])
end

local function money() : number return api.engine.util.finance.getPlayersBalance(api.engine.util.getPlayer()) or 0 end

local function find(key : string) : Engine.Entity
  local node = math.floor(tonumber(key:match("^(%d+)"))) as Engine.Entity
  for _, edge in ipairs(api.engine.system.streetSystem.getNode2StreetEdgeMap()[node] or {}) do
    if keyOf(baseOf(edge)) == key then return edge end
  end
  return nil
end

local function allEdges() : {Engine.Entity}
  local out, done = {} as {Engine.Entity}, {} as {Engine.Entity : boolean}
  for _, edges in pairs(api.engine.system.streetSystem.getNode2StreetEdgeMap()) do
    for _, edge in ipairs(edges) do
      if not done[edge] then
        done[edge] = true
        out[#out + 1] = edge
      end
    end
  end
  return out
end

-- The ways ---------------------------------------------------------------------------------------------------------

-- Way 1: the game's own replacement proposal, with the lock changed, sent on as a SimpleProposal.
local function way1(edge : Engine.Entity, want : boolean) : any
  local made = api.engine.util.proposal.replaceSegment(edge).proposal
  local segments = made.addedSegments
  segments[1].comp.roadDevelopmentLocked = want
  local proposal = api.type.SimpleProposal.new()
  proposal.streetProposal.edgesToAdd = segments
  proposal.streetProposal.edgesToRemove = { edge }
  proposal.streetProposal.nodeConfigsToAdd = made.nodeConfigsToAdd
  proposal.streetProposal.nodeConfigsToRemove = made.nodeConfigsToRemove
  return proposal
end

-- Way 2: the segment built by hand, as PR #53 did, with both end nodes' configs pointed at the new segment.
local function way2(edge : Engine.Entity, want : boolean) : any
  local new = -1 as Engine.Entity
  local segment = api.type.SegmentAndEntity.new()
  segment.entity = new
  segment.comp = baseOf(edge)
  segment.comp.roadDevelopmentLocked = want
  segment.type = 0
  segment.streetEdge = api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE_STREET) as Engine.Component.BaseEdgeStreet
  local rows, nodes = {} as {Proposal.BaseNodeLaneConnectionAndEntity}, {} as {Engine.Entity}
  local base = baseOf(edge)
  for _, node in ipairs({ base.node0, base.node1 }) do
    local old = api.engine.getComponent(node, api.type.ComponentType.BASE_NODE_CONFIG) as Engine.Component.BaseNodeConfig
    if not (old is nil) then
      local config = ((api.type as any) as UndeclaredTypes).BaseNodeConfig.new()
      local connections : {LaneConnection} = {}
      for i, c in ipairs(old.laneConnections) do
        local copy = (c as Cloneable).clone(c) as LaneConnection
        if copy.segment0 == edge then copy.segment0 = new end
        if copy.segment1 == edge then copy.segment1 = new end
        connections[i] = copy
      end
      local crosswalks : {Engine.Entity} = {}
      for i, e in ipairs(old.crosswalks) do crosswalks[i] = e == edge and new or e end
      config.laneConnections = connections
      config.crosswalks = crosswalks
      config.trafficLightPreference = old.trafficLightPreference
      config.doubleSlipSwitch = old.doubleSlipSwitch
      config.userModifiedLaneConnections = old.userModifiedLaneConnections
      config.userModifiedTrafficLightStates = old.userModifiedTrafficLightStates
      if old.trafficLightConfig ~= nil then
        config.trafficLightConfig = (old.trafficLightConfig as Cloneable).clone(old.trafficLightConfig) as Engine.Component.TrafficLightConfig
      end
      local row = api.type.BaseNodeLaneConnectionAndEntity.new()
      row.entity = node
      row.comp = config
      rows[#rows + 1] = row
      nodes[#nodes + 1] = node
    end
  end
  local proposal = api.type.SimpleProposal.new()
  proposal.streetProposal.edgesToAdd = { segment }
  proposal.streetProposal.edgesToRemove = { edge }
  proposal.streetProposal.nodeConfigsToAdd = rows
  proposal.streetProposal.nodeConfigsToRemove = nodes
  return proposal
end

local function command(way : string, edge : Engine.Entity, want : boolean) : Command<WorldBuildProposalCommandData>
  local proposal : any
  if way == "way1" then
    proposal = way1(edge, want)
  elseif way == "way2" then
    proposal = way2(edge, want)
  else
    proposal = api.engine.util.proposal.replaceSegment(edge)
  end
  -- No context and not player initiated: nobody is charged.
  return api.cmd.makeWorldBuildProposalCmd(proposal as SimpleProposal, nil, false, false)
end

-- Picking sections -------------------------------------------------------------------------------------------------

-- A country road of the map's own with nothing on it, or nil.
local function plainSection(edge : Engine.Entity) : Section
  local base = baseOf(edge)
  local t = templateOf(base.roadTemplate)
  if not (t.country and t.simBuildable) or base.type ~= api.type["enum"].BaseEdgeType.NORMAL or #base.objects > 0 then return nil end
  if ownerOf(edge) ~= "none" or api.engine.system.streetConnectorSystem.getConstructionEntityForEdge(edge) >= 0 then return nil end
  local a, b = base.position0, base.position1
  if (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 < 30 ^ 2 then return nil end
  local configs = 0
  for _, node in ipairs({ base.node0, base.node1 }) do
    if api.engine.getComponent(node, api.type.ComponentType.BASE_NODE_CONFIG) ~= nil then configs = configs + 1 end
  end
  return { edge = edge, key = keyOf(base), x = (a.x + b.x) / 2, y = (a.y + b.y) / 2, locked = base.roadDevelopmentLocked, configs = configs }
end

-- Takes up to `n` sections from the front of `list` that share no node with each other or with `used`.
local function takeApart(list : {Section}, n : integer, used : {string : boolean}) : {Section}
  local out : {Section} = {}
  for _, c in ipairs(list) do
    local a, b = c.key:match("^(%d+):(%d+)$")
    if #out < n and not used[a] and not used[b] then
      used[a], used[b] = true, true
      out[#out + 1] = c
    end
  end
  return out
end

local function begin(now : number) : State
  local s : State = { phase = "ways", nextAt = now + 1000, scanAt = now, waitUntil = 0, jobs = {}, cursor = 1, waiting = false,
    sites = {}, round = 0, logged = {}, news = 0, byHand = false }
  if not option.isOn((api.engine.config.getModParams()["trexarming_urban_development"] or {})[option.KEY]) then
    say("STOPPED: town growth control is Off. Turn it On in the mod's settings and start a new game. DONE")
    s.phase = "done"
    return s
  end
  local flagged = 0
  for _, name in pairs(api.res.streetTemplateRep.getAll()) do
    local t = templateOf(name)
    if t.country and t.simBuildable and t.initiallyLocked then flagged = flagged + 1 end
  end
  local country, locked = 0, 0
  local list : {Section} = {}
  for _, edge in ipairs(allEdges()) do
    local base = baseOf(edge)
    local t = templateOf(base.roadTemplate)
    if t.country and t.simBuildable then
      country = country + 1
      if base.roadDevelopmentLocked then locked = locked + 1 end
      list[#list + 1] = plainSection(edge)
    end
  end
  say(string.format("START way3: %d templates flagged in the game script, %d of the map's %d country road sections start locked, %d are plain",
    flagged, locked, country, #list))
  -- Sections whose two end nodes have a lane config first: those are what broke PR #53.
  table.sort(list, function(a : Section, b : Section) : boolean
    if a.configs ~= b.configs then return a.configs > b.configs end
    return (a.edge as integer) < (b.edge as integer)
  end)
  local picked = takeApart(list, 3, {})
  for i, way in ipairs({ "plain", "way1", "way2" }) do
    local c = picked[i]
    if c == nil then
      say(way .. " FAIL no plain country road section left to try it on")
    else
      say(string.format("%s will use the section at %.0f, %.0f: locked %s, %d end nodes with a lane config", way, c.x, c.y, tostring(c.locked), c.configs))
      s.jobs[#s.jobs + 1] = { name = way, way = way, key = c.key, want = way == "plain" or not c.locked }
      if way ~= "plain" then
        s.jobs[#s.jobs + 1] = { name = way .. "-back", way = way, key = c.key, want = c.locked }
      end
    end
  end
  return s
end

-- The phases -------------------------------------------------------------------------------------------------------

local function judge(s : State, job : Job)
  local edge = find(job.key)
  if edge == nil then
    say(string.format("%s FAIL no section between its two nodes any more, made %s, callback %s, error %s", job.name, tostring(job.made), job.callback, job.err))
    return
  end
  local base = baseOf(edge)
  local owner, spent = ownerOf(edge), money() - job.money
  local pass = job.made and job.callback ~= "false" and base.roadDevelopmentLocked == job.want and owner == job.owner
    and base.roadTemplate == job.template and spent == 0
  if pass and not job.name:find("back", 1, true) and (s.way == nil or s.way == "plain") then s.way = job.way end
  say(string.format("%s %s made %s, callback %s, locked %s (wanted %s), owner %s, same template %s, id %s, revision changed %s, money %+d, %.1f ms%s",
    job.name, pass and "PASS" or "FAIL", tostring(job.made), job.callback, tostring(base.roadDevelopmentLocked), tostring(job.want), owner,
    tostring(base.roadTemplate == job.template), edge == job.edge and "kept" or "new", tostring(revisionOf(edge) ~= job.revision), spent,
    job.ms, job.err and ", error: " .. job.err or ""))
end

-- One try per visit: notes what the section is, then the event sends the command; the next visit reads the result.
-- Returns whether a command has to go out once the state is saved.
local function ways(s : State, now : number) : boolean
  local job = s.jobs[s.cursor]
  if job == nil then
    s.phase = "lock"
    return false
  end
  if s.waiting then
    s.waiting = false
    s.cursor = s.cursor + 1
    judge(s, job)
    return false
  end
  local edge = find(job.key)
  if edge == nil then
    s.cursor = s.cursor + 1
    say(job.name .. " FAIL its section is gone")
    return false
  end
  job.edge, job.template, job.owner, job.revision, job.money = edge, baseOf(edge).roadTemplate, ownerOf(edge), revisionOf(edge), money()
  job.made, job.callback, job.ms = false, "none", 0
  s.waiting = true
  s.nextAt = now + CHECK_MS
  return true
end

local function buildingsNear(town : Engine.Entity, x : number, y : number) : integer, number
  local count, nearest = 0, math.huge
  for _, b in ipairs(api.engine.system.townBuildingSystem.getTown2BuildingMap()[town] or {}) do
    local p = entity_util.getPosition(b)
    local d = math.sqrt((p.x - x) ^ 2 + (p.y - y) ^ 2)
    if d <= NEAR then count = count + 1 end
    nearest = math.min(nearest, d)
  end
  return count, nearest
end

-- Two country sections beside the buildings of each of a few towns: one to be locked, one not.
local function lock(s : State, now : number)
  local used : {string : boolean} = {}
  for _, job in ipairs(s.jobs) do
    for node in job.key:gmatch("%d+") do used[node] = true end
  end
  for town in pairs(api.engine.system.townBuildingSystem.getTown2BuildingMap()) do
    if #s.sites < 2 * MAX_TOWNS then
      local at = entity_util.getPosition(town)
      local list : {Section} = {}
      for _, edge in ipairs(api.engine.util.octree.findEntitiesInCircle(api.type.Vec2f.new(at.x, at.y), 800, api.type.ComponentType.BASE_EDGE)) do
        if api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE_STREET) ~= nil then
          local c = plainSection(edge)
          if c ~= nil then
            local _, nearest = buildingsNear(town, c.x, c.y)
            c.dist = nearest
            if nearest <= NEAR then list[#list + 1] = c end
          end
        end
      end
      table.sort(list, function(a : Section, b : Section) : boolean return a.dist < b.dist end)
      local pair = takeApart(list, 2, used)
      if #pair == 2 then
        for i, c in ipairs(pair) do
          local want = i == 1
          s.sites[#s.sites + 1] = { town = town, key = c.key, x = c.x, y = c.y, locked = want, template = baseOf(c.edge).roadTemplate }
          if c.locked ~= want and s.way ~= nil then
            local ok, err = pcall(function() : string
              api.cmd.sendCommand(command(s.way, c.edge, want))
              return ""
            end)
            if not ok then say("GROW could not set a lock with " .. s.way .. ": " .. tostring(err)) end
          end
        end
      end
    end
  end
  say(string.format("GROW %d sections beside %d towns, locks set with %s", #s.sites, #s.sites / 2, s.way or "nothing, because no way passed"))
  s.nextAt = now + CHECK_MS
end

-- A section's template now, and whether it is no longer the country road it was. One that was split is read at its middle.
local function outcome(site : Site) : string, boolean
  local edge = find(site.key)
  if edge ~= nil then
    local template = baseOf(edge).roadTemplate
    return short(template), template ~= site.template
  end
  local changed = false
  local found : {string} = {}
  for _, e in ipairs(api.engine.util.octree.findEntitiesInCircle(api.type.Vec2f.new(site.x, site.y), 10, api.type.ComponentType.BASE_EDGE)) do
    if api.engine.getComponent(e, api.type.ComponentType.BASE_EDGE_STREET) ~= nil then
      local template = baseOf(e).roadTemplate
      found[#found + 1] = short(template)
      changed = changed or template ~= site.template
    end
  end
  return "split or removed, now " .. table.concat(found, "+"), changed
end

-- Returns whether the phase is over.
local function grow(s : State, now : number) : boolean
  if s.round == 0 then
    for i, site in ipairs(s.sites) do
      local edge = find(site.key)
      if edge ~= nil then site.locked = baseOf(edge).roadDevelopmentLocked end
      site.buildings = (buildingsNear(site.town, site.x, site.y))
      local c = (api.engine.getComponent(site.town, api.type.ComponentType.TOWN) as Engine.Component.Town).initialLandUseCapacities
      site.initial = { c[1] + 400, c[2] + 400, c[3] + 400 }
      say(string.format("GROW section %d in %s at %.0f, %.0f: locked %s", i, api.engine.util.getEntityName(site.town), site.x, site.y, tostring(site.locked)))
    end
  end
  s.round = s.round + 1
  if s.round > ROUNDS or #s.sites == 0 then return true end
  local streets = s.round >= STREETS_FROM
  for _, site in ipairs(s.sites) do
    local _, changed = outcome(site)
    if changed and not site.locked then streets = false end
  end
  if streets and s.round == STREETS_FROM then say("GROW no unlocked section changed yet, so the calls may now develop streets too") end
  for _, site in ipairs(s.sites) do
    -- The call resets the capacities to what is built, which leaves nothing to build: ask for more before and after it.
    api.cmd.sendCommand(api.cmd.makeTownSetInitialLandUseCapacitiesCmd(site.town, site.initial))
    api.cmd.sendCommand(api.cmd.makeTownDevelopAtCmd(api.type.Vec2f.new(site.x, site.y), streets, false))
    api.cmd.sendCommand(api.cmd.makeTownSetInitialLandUseCapacitiesCmd(site.town, site.initial))
  end
  s.nextAt = now + (s.round == ROUNDS and SETTLE_MS or ROUND_MS)
  return false
end

local function report(s : State, now : number)
  local total : {boolean : integer} = { [true] = 0, [false] = 0 }
  local changes : {boolean : integer} = { [true] = 0, [false] = 0 }
  for i, site in ipairs(s.sites) do
    local template, changed = outcome(site)
    total[site.locked] = total[site.locked] + 1
    if changed then changes[site.locked] = changes[site.locked] + 1 end
    say(string.format("GROW section %d: locked %s, changed %s, %s -> %s, buildings near it %d -> %d", i, tostring(site.locked), tostring(changed),
      short(site.template), template, site.buildings, (buildingsNear(site.town, site.x, site.y))))
  end
  local verdict = "INCONCLUSIVE"
  if changes[true] > 0 then
    verdict = "FAIL"
  elseif changes[false] > 0 and total[true] > 0 then
    verdict = "PASS"
  end
  say(string.format("GROW %s locked sections changed: %d of %d, unlocked sections changed: %d of %d", verdict, changes[true], total[true], changes[false], total[false]))
  if not s.byHand then say("WAITING for a street converted to a country road by hand") end
  s.waitUntil = now + HAND_MS
end

-- Logs each section that became a country road or stopped being one since this copy's last scan.
local function scan(s : State) : string
  local since = timing.ms()
  local before = seen
  local now : {string : Seen} = {}
  local country : {string : boolean} = {}
  for _, edge in ipairs(allEdges()) do
    local base = baseOf(edge)
    local key, template = keyOf(base), base.roadTemplate
    if country[template] == nil then country[template] = templateOf(template).country end
    now[key] = { country = country[template], locked = base.roadDevelopmentLocked, template = template }
    local old = before ~= nil and before[key] or nil
    local is = country[template]
    if before ~= nil and (old == nil and is or old ~= nil and old.country ~= is) then
      local id = key .. ":" .. revisionOf(edge)
      if not s.logged[id] and (old ~= nil or s.news < 30) then
        s.logged[id] = true
        local what = "NEW country road section"
        if old == nil then
          s.news = s.news + 1
        elseif is then
          what = "CONVERTED street to country"
          s.byHand = true
        else
          what = "CONVERTED country to street, lock before " .. tostring(old.locked)
        end
        say(string.format("%s: %s -> %s, locked %s, owner %s, at %.0f, %.0f", what, old ~= nil and short(old.template) or "nothing", short(template),
          tostring(base.roadDevelopmentLocked), ownerOf(edge), base.position0.x, base.position0.y))
      end
    end
  end
  if before == nil and not s.logged.scan then
    s.logged.scan = true
    say(string.format("one scan of all roads takes %.0f ms", timing.ms() - since))
  end
  seen = now
  return ""
end

-- Runs the phase that is due. Returns whether a command has to go out once the state is saved.
local function step(s : State, now : number) : boolean
  if s.phase == "ways" then return ways(s, now) end
  local over = true
  if s.phase == "lock" then
    lock(s, now)
  elseif s.phase == "grow" then
    over = grow(s, now)
  elseif s.phase == "report" then
    report(s, now)
  elseif s.phase == "wait" then
    over = s.byHand or now >= s.waitUntil
    if over then say(s.byHand and "DONE" or "DONE, but no street was converted by hand") end
  end
  if over then s.phase = NEXT[s.phase] end
  return false
end

local M : GameScript<State> = {
  update = function(_userParams : table, state : GameScriptState<State>, dt : number) : any
    if dt == 0 then return nil end
    local now = gameMs()
    local s = state:get()
    if s.phase == nil then
      state:subscribeToEvent(EVENT)
      local ok, first = pcall(begin, now)
      if not ok then
        say("PROBLEM at the start, nothing was tested: " .. tostring(first) .. " DONE")
        first = { phase = "done", jobs = {}, scanAt = 0 } as State
      end
      state:set(first as State)
      return nil
    end
    local save, send = false, false
    if now >= s.scanAt and (s.phase ~= "done" or next(s.jobs) ~= nil) then
      save = true
      s.scanAt = now + SCAN_MS
      local ok, err = pcall(scan, s)
      if not ok then say("PROBLEM in the road scan: " .. tostring(err)) end
    end
    if s.phase ~= "done" and now >= s.nextAt then
      save = true
      local phase, job = s.phase, s.jobs[s.cursor]
      local ok, result = pcall(step, s, now)
      if ok then
        send = result as boolean
      else
        say("PROBLEM in " .. phase .. ": " .. tostring(result))
        if phase ~= "ways" then
          s.phase = NEXT[phase]
        elseif s.jobs[s.cursor] == job then   -- it failed before the try was sent or counted
          s.cursor = s.cursor + 1
        end
      end
    end
    if save then state:set(s) end
    if send then api.cmd.sendCommand(api.cmd.makeScriptingSendEventCmd("", "RoadTest", EVENT, { cursor = s.cursor } as table)) end
    return nil
  end,

  handleEvent = function(_userParams : table, state : GameScriptState<State>, _src : string, _id : string, name : string, param : any) : any
    if name ~= EVENT then return nil end
    local cursor = (param as Event).cursor
    local function note(change : function(Job))
      local s = state:get()
      change(s.jobs[cursor])
      state:set(s)
    end
    local job = state:get().jobs[cursor]
    local since = timing.ms()
    local ok, err = pcall(function() : string
      local cmd = command(job.way, job.edge, job.want)
      note(function(j : Job) j.made = true end)
      local sent, refused = pcall(function() : string
        api.cmd.sendCommand(cmd, function(_data : WorldBuildProposalCommandData, success : boolean)
          say(string.format("%s callback: success %s after %.1f ms", job.name, tostring(success), timing.ms() - since))
          note(function(j : Job) j.callback = tostring(success) end)
        end)
        return ""
      end)
      if not sent then
        say(job.name .. " callback refused, sent without one: " .. tostring(refused))
        note(function(j : Job) j.callback = "refused" end)
        api.cmd.sendCommand(cmd)
      end
      return ""
    end)
    local ms = timing.ms() - since
    note(function(j : Job)
      j.ms = ms
      if not ok then j.err = tostring(err) end
    end)
    return nil
  end,
}

return M
