-- PURE: how tall a building may get next to its neighbours: at most one level above what is typical nearby, so that no few
-- buildings of a town tower over the rest. "Typical" is the middle level (the lower middle of an even number) of the town's other
-- buildings of any type within a radius; 1 where there are none. Nothing here lowers or removes a building.
-- `sites` are the buildings of one town, `levelOf(k)` the level of the k-th. No engine globals and no module loads.
local M : TownNeighbours = {}

-- Every log line about this rule starts with this.
M.PREFIX = "TTALL"

local TOP_LEVEL <const> = 4

function M.typical(sites : {TownBuildingSite}, levelOf : function(integer) : integer, k : integer, radius : number) : integer
  local count : {integer} = { 0, 0, 0, 0 }
  local total = 0
  local x, y = sites[k].x, sites[k].y
  local limit = radius * radius
  for i, b in ipairs(sites) do
    local dx, dy = b.x - x, b.y - y
    if i ~= k and dx * dx + dy * dy <= limit then
      local level = levelOf(i)
      count[level] = count[level] + 1
      total = total + 1
    end
  end
  local below = 0
  for level = 1, TOP_LEVEL do
    below = below + count[level]
    if total > 0 and below * 2 >= total then return level end
  end
  return 1
end

-- Whether the k-th building may be raised. At the top level a raise adds capacity only. A level 1 building always may.
function M.mayRise(sites : {TownBuildingSite}, levelOf : function(integer) : integer, k : integer, radius : number) : boolean
  local level = levelOf(k)
  return level == 1 or math.min(level + 1, TOP_LEVEL) <= M.typical(sites, levelOf, k, radius) + 1
end

-- Where to send a request for the point (x, y), whose nearest building is of type `kind`. The engine picks the building it raises,
-- nearly always one within `reach` of the point and mostly the one at the point. So when a building in reach may not rise, the
-- request goes to one that may: the lowest, drawn by `rand` among equals, and only of type `kind`, because a new building takes
-- the type of the building nearest to the request. Returns whether the request may raise buildings, the building it will most likely
-- raise (nil when none is in reach), and whether it must be sent to that building instead of to the point.
function M.steer(sites : {TownBuildingSite}, levelOf : function(integer) : integer, x : number, y : number, kind : integer, reach : number, radius : number, rand : function() : number) : boolean, integer, boolean
  local tooTall = false
  local nearest : integer = nil
  local nearestAt : number = math.huge
  local lowest = TOP_LEVEL + 1
  local best : {integer} = {}
  for k, b in ipairs(sites) do
    local dx, dy = b.x - x, b.y - y
    local d = dx * dx + dy * dy
    if d <= reach * reach then
      if d < nearestAt then nearest, nearestAt = k, d end
      if not M.mayRise(sites, levelOf, k, radius) then
        tooTall = true
      elseif b.type == kind and levelOf(k) <= lowest then
        if levelOf(k) < lowest then lowest = levelOf(k); best = {} end
        best[#best + 1] = k
      end
    end
  end
  if not tooTall then return true, nearest, false end
  if #best == 0 then return false, nearest, false end
  return true, best[math.floor(rand() * #best) + 1], true
end

-- How many buildings stand more than one level above what is typical around them.
function M.countTowers(sites : {TownBuildingSite}, levelOf : function(integer) : integer, radius : number) : integer
  local n = 0
  for k = 1, #sites do
    local level = levelOf(k)
    if level > 2 and level > M.typical(sites, levelOf, k, radius) + 1 then n = n + 1 end
  end
  return n
end

-- A site where no building may rise.
function M.refusedLine(town : string, x : number, y : number) : string
  return string.format("%s REFUSED %s at (%.0f,%.0f): no building of its type in reach may rise above its neighbours", M.PREFIX, town, x, y)
end

-- A request sent to a low building instead of to the point that was drawn.
function M.aimedLine(town : string, x : number, y : number, at : TownBuildingSite, level : integer) : string
  return string.format("%s AIMED %s at the L%d building at (%.0f,%.0f) instead of (%.0f,%.0f)", M.PREFIX, town, level, at.x, at.y, x, y)
end

-- One line per town now and then. `levels` is the text of density.levelText; `refused` and `aimed` count since the take-over.
function M.townLine(town : string, levels : string, towers : integer, refused : integer, aimed : integer) : string
  return string.format("%s TOWN %s: buildings %s; %d more than one level above typical; so far %d sites refused, %d requests aimed lower",
    M.PREFIX, town, levels, towers, refused, aimed)
end

return M
