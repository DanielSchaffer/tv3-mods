-- ENGINE (GUI): how the stalled town alert looks and what a click does. One alert per town, for one of two causes:
-- "density" (the density rule holds its growth back, `missing` names what it waits for) or "road" (no room along its roads).
-- No hudIcon: an icon on the town's label would stay when the alert is muted or dismissed.
local lang_util = ug_require "::/scripts/lang_util.tl" as LangUtil
local notification_util = ug_require "::/game_mechanics/notifications/notification_util.tl" as NotificationUtil

local data : NotificationType<StalledTownParams> = {}

data.useDataState = function(params : StalledTownParams, simParams : StalledTownSimParams) : NotificationGuiData
  local stall = params.param
  local description : string
  if stall.cause == "density" then
    description = lang_util.format(_("{town} has stopped growing. Missing: {missing}"), {
      town = simParams.townName,
      missing = table.concat(stall.missing, ", "),
    })
  else
    description = lang_util.format(_("{town} has stopped growing. It needs more road to build along"), { town = simParams.townName })
  end

  local sounds = api.gui.genericRep.get(api.gui.genericRep.find("::/game_mechanics/towns/sound/town_sfx.gres")).data as TownSFX
  return {
    title = _("Town Has Stopped Growing"),
    description = description,
    icon = "::/game_mechanics/notifications/gui/icons/town_no_road_connection.tga",
    wouldClick = notification_util.makeDefaultWouldClick(params.entities),
    onClick = notification_util.makeDefaultOnClick(params.entities),
    soundOnMount = sounds.Decline,
  }
end

return data
