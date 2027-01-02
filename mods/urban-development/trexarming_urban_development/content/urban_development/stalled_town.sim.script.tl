-- ENGINE: the simulation side of the stalled town alert. Keeps the town's name for the GUI, which may show the alert in the
-- log after the town is gone. Runs when the alert is added and then about every 30th tick.
local entity_util = ug_require "::/scripts/entity_util.tl" as EntityUtil

local data : NotificationSimType<StalledTownParams> = {}

data.updateData = function(params : StalledTownParams, old : StalledTownSimParams) : StalledTownSimParams
  local town = params.entities[1]
  if not entity_util.entityChanged0(town) then old.townName = entity_util.getEntityName(town.entity) end
  return old
end

return data
