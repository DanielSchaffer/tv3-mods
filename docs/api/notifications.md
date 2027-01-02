# Notifications

Evidence: read from the installed game's files (`notifications.script.tl`, `notification_util.tl`, `notifications.d.tl`) and the tf3-docs reference. Not tested in game unless marked.

## Mod notification type

Same base name, two files under mod `content/`:

1. **`.res.lua`** — `type = "notification"`, `data = { guiType, label, initiallyIgnoredType, simUpdateScript? }`. `guiType` is `Info`, `Caution`, `Problem`, `Opportunity` or `Achievement`; it picks the colour and the filter group in the notification log.
2. **`.script` / `.script.lua`** — `{ useDataState = function(params, simParams) → NotificationGuiData end }`. It runs in the GUI.
3. Optional **sim update script** — `simUpdateScript = resolve("<name>.sim.script@updateData")` in the `.res.lua`. `updateData(params, oldSimParams) → simParams` runs on the simulation side when the notification is added and then about every 30th tick. Use it to copy data the GUI cannot read later, such as the name of an entity that may be removed. Base types such as `overcrowding` use it.

`notification_util` maps `.script` → `.res`. The type name to send is `"<modId>::/<path>.script"`. When no such `.res` is found, the type counts as `Unknown` and its sim script doesn't run (`notification_util.tl`). **files**

A mod can have its own type: the game's fifth campaign mission, which is packaged as a mod, ships one (`lasse_notification`) and sends it as `"urbangames_campaign_mission_05::/mission/tasks/lasse/lasse_notification.script"`. It has no sim script and is sent with `add`. **files**

A sim script gets `{}` as `oldSimParams` the first time (`addNotification`). **files**

Example res:

```lua
function data()
  return {
    type = "notification",
    data = {
      guiType = "Info",
      label = _("My mod alert"),
      initiallyIgnoredType = false,
    },
  }
end
```

**LIVE:** whether `.script.lua` notification types load (base uses `.tl`, and a `.script.tl` loads in a mod: [teal.md](teal.md)).

## `NotificationGuiData` (`notifications.d.tl`)

`title`, `description`, `icon`, optional `wouldClick()`, `onClick(stack)`, `soundOnMount`, `progress`, `status`, `hudIcon`, …

- `hudIcon` puts an icon above the entity for as long as a persistent notification lasts. Leave it out for an alert that lives only in the alert row and the log. **files**
- For a click that moves the camera to an entity and selects it, use `notification_util.makeDefaultOnClick(entities)` and `makeDefaultWouldClick(entities)`. They take `EntityAndRevision` values and use the first entity that still exists (`api.gui.camera.followEntity(entity, true)`, then `api.gui.fireReactEvent("selectEntity", { entity, stack })`). **files**
- `soundOnMount` is a list of sound files, one of which plays when the icon first appears. The entry stores that it has played, so a loaded save doesn't play it again. Town sounds: `api.gui.genericRep`, `::/game_mechanics/towns/sound/town_sfx.gres` (`Decline`, `Plunge`, `LevelUp`). **files**
- `useDataState` needs no React state of its own: `animaldespawn` and others just return the table. **files**

Icons: paths omit `@2x` (file may be `name@2x.tga`). Finance-related base icons include `::/game_mechanics/finance/icons/symbol_hand_dollar.tga`, `::/gui/context_helper/icons/menu_loans.tga`.

## Send `add`

```text
api.cmd.sendCommand(
  api.cmd.makeScriptingSendEventCmd("", "Notifications", "add", notification))
```

`Notification`: `type` (resource name string), `params`, `autoDismissDuration` (game-time ms), …

Handler (`notifications.script.tl:727–735`): `id == "Notifications"`, `name == "add"`. Dropped when `notificationsState.paused`.

A notification expires (is hidden from pop-ups) when `autoDismissDuration` has passed, or when `params.entities` is a non-empty list of `EntityUtil.EntityAndRevision` and every one of those entities has changed or is gone.

`add` with a type of the game's own works from a mod's game script: the marketing notification does. **game** (2026-12-30, Urban Development)

None of the game's own types takes a text of the sender's: the params only fill names or numbers into fixed sentences. An alert with other words needs its own type. **files**

Other names: `dismiss`, `enlist`, `updatePersistent`, `removePersistent`, `updateIgnoredTypes`, `pause`, `initialSound`.

## Persistent notifications (`updatePersistent`)

For a condition that lasts and ends by itself. Send the **full list** for the type each time it changes:

```text
api.cmd.sendCommand(api.cmd.makeScriptingSendEventCmd("", "Notifications", "updatePersistent", {
  type = "<modId>::/<path>.script",
  entitiesAndParam = { { entities = { entityAndRevision0 }, param = …, compareState = … }, … },
}))
```

All **files** (`notification_util.updatePersistentNotifications`, handler `notifications.script.tl:736-742`):

- The type's scripts get `params = { entities, param }`, or `param` alone with `passOnlyParam = true`. Make the entities with `entity_util.makeEntityAndRevision0(entity)`, which is `nil` for a removed entity.
- An item whose `compareState` equals a stored one keeps that notification and replaces its params, so the text changes without a new alert or sound, and a dismissed one stays dismissed. Without `compareState`, entities and param are compared instead, so any change makes a new notification.
- A stored notification that matches nothing in the list is cleared: marked dismissed and expired, and kept in the log. An empty `entitiesAndParam` clears them all.
- Notifications are in the script's saved state, so they come back with the save and needn't be sent again.
- A mission's pause doesn't stop it, unlike `add`.
- For the game's own persistent types the base script sends its own list in `update`, which clears anything a mod has sent for them. Send those with `add` and an `autoDismissDuration`.
- `notification_util.externalGetNotificationsState()` gives the stored state: `history` (ids, oldest first) and `notifications[id]` with `notification`, `dismissed`, `expired` and `persisting`.

## Dismissing

A right click on an icon sends `dismiss` with `{ id }`, which sets `dismissed` on the stored entry; the log can show it again (`enlist`). The icons are the entries that are not dismissed. **files** (`gui/notification_popups.tl`)

## Mission pause

`initMission` sets `notificationsState.paused = true` until the mission script unpauses it (`notifications.script.tl:707–711`). While paused, the script's `update` does nothing, so stored notifications are not refreshed either.

## Ignored types

Players filter types via log UI (`updateIgnoredTypes`, param `{ ignoredTypes = {[type] = true}, ignoredGuiTypes = {…}, ignoreFully = boolean }`). Types with `initiallyIgnoredType = true` start ignored.

An ignored type is still **stored**, but marked dismissed and untracked, so it shows in the log and not as a pop-up (`notification_util.tl:144–145`). Only when `ignoreFully` is true is an `add` for an ignored type dropped (`notification_util.tl:137`). The history keeps 100 entries; persistent notifications stay.