-- ENGINE: locks the plain country roads around a town, so the town developer does not turn them into town streets
-- (BaseEdge.roadDevelopmentLocked), and takes those locks off again. The lock is set without player ownership, which is
-- what the game's Locking Tool adds and what brings upkeep.
-- A script changes a road by building it anew (docs/api/builder-proposals.md), so the segment gets a new entity; its two
-- nodes stay, and `locks` records the segments by them: the template of one the mod locked, UNLOCKED for one of those
-- that the player unlocked, which is never locked again, or FAILED for one the game refused, which is not tried again.
-- Only templates that are both `country` and `simBuildable` count: highways, tram track and the bus lane and barrier
-- roads are `country` only. And only sections that are nobody's are touched: not the player's roads (the Locking Tool's
-- among them), not roads that belong to a construction, and not roads already locked. Sections with objects on them
-- (stops, signals) are left alone: building those anew has not been tried in game.
local M : TownRoadLock = {}

local UNLOCKED <const> = ""
local FAILED <const> = "failed"

local plain : {string : boolean} = {}   -- a cache: whether a template is a plain country road

local function plainCountry(template : string) : boolean
  if plain[template] == nil then
    local t = api.res.streetTemplateRep.get(api.res.streetTemplateRep.find(template))
    plain[template] = t.country and t.simBuildable
  end
  return plain[template]
end

local function nodeKey(base : Engine.Component.BaseEdge) : string
  local a, b = base.node0 as integer, base.node1 as integer
  return math.floor(math.min(a, b)) .. ":" .. math.floor(math.max(a, b))
end

local function owned(edge : Engine.Entity) : boolean
  return api.engine.getComponent(edge, api.type.ComponentType.PLAYER_OWNED) ~= nil
end

local function ofConstruction(edge : Engine.Entity) : boolean
  return api.engine.system.streetConnectorSystem.getConstructionEntityForEdge(edge) >= 0
end

local function baseOf(edge : Engine.Entity) : Engine.Component.BaseEdge
  return api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE) as Engine.Component.BaseEdge
end

-- Builds the same segment again with the lock set or cleared. replaceSegment also gives the lane connections of the two
-- end nodes for the new segment; without them the game refuses the command. No build context and not player initiated.
-- Made just before it is sent: the command before it may have rebuilt a segment at the same node.
local function send(edge : Engine.Entity, value : boolean)
  local made = api.engine.util.proposal.replaceSegment(edge).proposal
  local segments = made.addedSegments
  segments[1].comp.roadDevelopmentLocked = value
  local proposal = api.type.SimpleProposal.new()
  proposal.streetProposal.edgesToAdd = segments
  proposal.streetProposal.edgesToRemove = { edge }
  proposal.streetProposal.nodeConfigsToAdd = made.nodeConfigsToAdd
  proposal.streetProposal.nodeConfigsToRemove = made.nodeConfigsToRemove
  api.cmd.sendCommand(api.cmd.makeWorldBuildProposalCmd(proposal, nil, false, false))
end

-- Counts one segment in `out`, brings its record up to date and returns whether it is one to lock.
local function look(edge : Engine.Entity, locks : {string : string}, out : TownRoadLock.Visit) : boolean
  local base = baseOf(edge)
  local key, template, locked = nodeKey(base), base.roadTemplate, base.roadDevelopmentLocked
  local was = locks[key]
  local ours = was ~= nil and was ~= UNLOCKED and was ~= FAILED
  if ours and template ~= was then
    out.changed[#out.changed + 1] = string.format("%s -> %s, still locked %s, at %.0f, %.0f", was, template, tostring(locked),
      base.position0.x, base.position0.y)
    was = locked and template or nil   -- rebuilt without the lock, not unlocked by the player: a country road is locked again
    locks[key] = was
  end
  if not plainCountry(template) then
    if not locked then locks[key] = nil end   -- made a street: locked again if it is made a country road again
    return false
  end
  if locked then
    if ours then out.held = out.held + 1 end
    return false
  end
  if owned(edge) then
    out.owned = out.owned + 1
  elseif ofConstruction(edge) then
    return false
  elseif was == FAILED then
    out.refused = out.refused + 1
  elseif was ~= nil then
    locks[key] = UNLOCKED
    out.unlocked = out.unlocked + 1
  elseif #base.objects > 0 then
    out.objects = out.objects + 1
  else
    return true
  end
  return false
end

-- Locks the plain country roads around `town` that have no record. `save` runs after they are recorded and before the
-- first is sent, so a lock can always be taken off again.
function M.lock(x : number, y : number, radius : number, locks : {string : string}, save : function()) : TownRoadLock.Visit
  local out : TownRoadLock.Visit = { sent = 0, failed = 0, missing = 0, held = 0, objects = 0, unlocked = 0, refused = 0, owned = 0, changed = {} }
  local edges, keys = {} as {Engine.Entity}, {} as {string}
  for _, edge in ipairs(api.engine.util.octree.findEntitiesInCircle(api.type.Vec2f.new(x, y), radius, api.type.ComponentType.BASE_EDGE)) do
    if api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE_STREET) ~= nil and look(edge, locks, out) then
      local base = baseOf(edge)
      edges[#edges + 1], keys[#keys + 1] = edge, nodeKey(base)
      locks[nodeKey(base)] = base.roadTemplate
    end
  end
  if #edges == 0 then return out end
  save()
  for i, edge in ipairs(edges) do
    local ok, err = pcall(function() : string send(edge, true); return "" end)
    if ok then
      out.sent = out.sent + 1
    else
      locks[keys[i]] = FAILED
      out.failed = out.failed + 1
      out.err = out.err or tostring(err)
    end
  end
  -- A command that did not throw can still have done nothing, and `update` allows no callback that would say so.
  local node2edges = api.engine.system.streetSystem.getNode2StreetEdgeMap()
  for _, key in ipairs(keys) do
    if locks[key] ~= FAILED then
      local locked = false
      for _, edge in ipairs(node2edges[math.floor(tonumber(key:match("^(%d+)"))) as Engine.Entity] or {}) do
        local base = baseOf(edge)
        if nodeKey(base) == key and base.roadDevelopmentLocked then locked = true end
      end
      if not locked then out.missing = out.missing + 1 end
    end
  end
  return out
end

-- Takes the mod's locks off. A record goes when its section is dealt with, except that of a section the player
-- unlocked; one whose send throws, or that got an object such as a stop since, stays for the next try.
-- Returns how many were sent, how many failed, how many wait because of an object, and the first error.
function M.unlock(locks : {string : string}) : integer, integer, integer, string
  local keys : {string} = {}
  for key, was in pairs(locks) do
    if was == FAILED then
      locks[key] = nil
    elseif was ~= UNLOCKED then
      keys[#keys + 1] = key
    end
  end
  if #keys == 0 then return 0, 0, 0, nil end
  local node2edges = api.engine.system.streetSystem.getNode2StreetEdgeMap()
  local sent, failed, waiting, failure = 0, 0, 0, nil as string
  for _, key in ipairs(keys) do
    local node = math.floor(tonumber(key:match("^(%d+)"))) as Engine.Entity
    local ok, err = pcall(function() : string
      local left : string = nil
      for _, edge in ipairs(node2edges[node] or {}) do
        -- nil for a neighbour at the same node that this loop has built anew.
        local base = api.engine.entityExists(edge) and baseOf(edge) or nil
        if base ~= nil and nodeKey(base) == key then
          if not base.roadDevelopmentLocked then
            if plainCountry(base.roadTemplate) then left = UNLOCKED end
          elseif not owned(edge) and not ofConstruction(edge) then
            if #base.objects > 0 then
              left = locks[key]
              waiting = waiting + 1
            else
              send(edge, false)
              sent = sent + 1
            end
          end
        end
      end
      locks[key] = left
      return ""
    end)
    if not ok then
      failed = failed + 1
      failure = failure or tostring(err)
    end
  end
  return sent, failed, waiting, failure
end

return M
