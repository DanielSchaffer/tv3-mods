-- ENGINE: locks the map's plain country roads around a town, so the town developer does not turn them into town streets
-- (BaseEdge.roadDevelopmentLocked), and takes those locks off again. The lock is set without player ownership, which is
-- what the game's Locking Tool adds and what brings upkeep. A script changes a road by building it anew, so the segment
-- gets a new entity, whose id may be an old one again (seen for buildings, not tried for roads); its two nodes stay, and
-- `locks` records the segments by them: true for one the mod locked, false
-- for one of those that the player unlocked, which is never locked again.
-- Only templates that are both `country` and `simBuildable` count: highways, tram track and the bus lane and barrier
-- roads are `country` only. And only sections that are nobody's are touched: not the player's roads (the Locking Tool's
-- among them), not roads that belong to a construction, and not roads already locked.
local M : TownRoadLock = {}

local record Seen
  revision : string
  what : string   -- "unlocked" (a plain country road that is left unlocked), "owned" (by the player) or "" (anything else)
end

-- What each segment around a town was at the town's last visit. A cache, by town: a visit reads only the segments that
-- are not in it or whose revision changed, which also covers an id used again.
local known : {Engine.Entity : {Engine.Entity : Seen}} = {}

local function revisionOf(edge : Engine.Entity) : string
  local num = api.engine.getRevision(edge).num
  return num[1] .. ":" .. num[2] .. ":" .. num[3]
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

-- Builds the same segment again with the lock set or cleared. No build context and not player initiated.
-- The component getComponent returns is read only; the segment holds a copy of it, which can be written.
local function send(edge : Engine.Entity, value : boolean)
  local segment = api.type.SegmentAndEntity.new()
  segment.entity = -1 as Engine.Entity
  segment.comp = baseOf(edge)
  segment.comp.roadDevelopmentLocked = value
  segment.type = 0   -- street
  segment.streetEdge = api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE_STREET) as Engine.Component.BaseEdgeStreet
  local proposal = api.type.SimpleProposal.new()
  proposal.streetProposal.edgesToRemove = { edge }
  proposal.streetProposal.edgesToAdd = { segment }
  api.cmd.sendCommand(api.cmd.makeWorldBuildProposalCmd(proposal, nil, false, false))
end

local function plainCountry(template : string) : boolean
  local t = api.res.streetTemplateRep.get(api.res.streetTemplateRep.find(template))
  return t.country and t.simBuildable
end

-- What a segment is (see `Seen`), or "new" for one to lock. Brings its record up to date.
local function look(edge : Engine.Entity, locks : {string : boolean}) : string
  if api.engine.getComponent(edge, api.type.ComponentType.BASE_EDGE_STREET) == nil then return "" end
  local base = baseOf(edge)
  if base.roadDevelopmentLocked then return "" end
  local key = nodeKey(base)
  if not plainCountry(base.roadTemplate) then
    if locks[key] then locks[key] = nil end   -- made a street: locked again if it is made a country road again
    return ""
  end
  if owned(edge) then return "owned" end
  if ofConstruction(edge) then return "" end
  if locks[key] == nil then return "new" end
  locks[key] = false
  return "unlocked"
end

-- Locks the plain country roads around `town` that appeared since its last visit and have no record. `save` runs after
-- they are recorded and before the first is sent, so a lock can always be taken off again.
-- Returns how many were sent, how many others are unlocked, how many the player owns, and the first error.
function M.lock(town : Engine.Entity, x : number, y : number, radius : number, locks : {string : boolean}, save : function()) : integer, integer, integer, string
  local before, now = known[town] or {}, {} as {Engine.Entity : Seen}
  local edges : {Engine.Entity} = {}
  local unlocked, players = 0, 0
  for _, edge in ipairs(api.engine.util.octree.findEntitiesInCircle(api.type.Vec2f.new(x, y), radius, api.type.ComponentType.BASE_EDGE)) do
    local revision, seen = revisionOf(edge), before[edge]
    local what = seen ~= nil and seen.revision == revision and seen.what or look(edge, locks)
    if what == "new" then
      locks[nodeKey(baseOf(edge))] = true
      edges[#edges + 1] = edge   -- not cached: the next visit reads what the lock made of it
    else
      if what == "unlocked" then
        unlocked = unlocked + 1
      elseif what == "owned" then
        players = players + 1
      end
      now[edge] = { revision = revision, what = what }
    end
  end
  known[town] = now
  if #edges == 0 then return 0, unlocked, players, nil end
  save()
  local sent, failure = 0, nil as string
  for _, edge in ipairs(edges) do
    local ok, err = pcall(function() : string send(edge, true); return "" end)
    if ok then
      sent = sent + 1
    else
      locks[nodeKey(baseOf(edge))] = nil
      now[edge] = { revision = revisionOf(edge), what = "unlocked" }   -- not tried again until the save is loaded
      failure = failure or tostring(err)
    end
  end
  return sent, unlocked, players, failure
end

-- Takes the mod's locks off. A record goes when its section is dealt with, except that of a section the player
-- unlocked; one whose send throws stays for the next try. Returns how many were sent and the first error.
function M.unlock(locks : {string : boolean}) : integer, string
  local keys : {string} = {}
  for key, ours in pairs(locks) do
    if ours then keys[#keys + 1] = key end
  end
  if #keys == 0 then return 0, nil end
  local node2edges = api.engine.system.streetSystem.getNode2StreetEdgeMap()
  local sent, failure = 0, nil as string
  for _, key in ipairs(keys) do
    local node = math.floor(tonumber(key:match("^(%d+)"))) as Engine.Entity
    local ok, err = pcall(function() : string
      local left : boolean = nil
      for _, edge in ipairs(node2edges[node] or {}) do
        local base = baseOf(edge)
        if base ~= nil and nodeKey(base) == key then
          if not base.roadDevelopmentLocked then
            if plainCountry(base.roadTemplate) then left = false end
          elseif not owned(edge) and not ofConstruction(edge) then
            send(edge, false)
            sent = sent + 1
          end
        end
      end
      locks[key] = left
      return ""
    end)
    if not ok then failure = failure or tostring(err) end
  end
  return sent, failure
end

return M
