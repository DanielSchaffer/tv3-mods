# Builder proposal events

## Event names

Subscribe from game script (`initNewGame` / `handleLegacy` or lazy in `update`):

| `name` | When |
|--------|------|
| `builder.proposalCreate` | Construction preview; cost known |
| `builder.proposalPrepareForApply` | Just before apply (company reserves permits) |
| `builder.proposalApply` | Construction applied |

GUI-initiated commands from events after `proposalCreate` still execute on the **next simulation step**, so cash credited there arrives before a later apply click under normal pacing, not necessarily before synchronous apply in the same frame.

## Payload

Positional table, not named fields:

```text
param as { Proposal, ProposalData [, {Entity} result ] }
proposal = param[1]
data     = param[2]
```

(`company.script.tl:561–563`, `mission_sim.script.tl:270–283`.)

- **Cost:** `data.costs`
- **Errors:** `data.errorState.critical`, `messages`, `warnings`, `infos`

**LIVE:** whether `data.costs` always matches UI; whether money errors clear when cash rises after a failed apply.

## Handler thread

Base `company.script` subscribes in engine `handleEvent`, handles permits in **`guiHandleEvent`**. Mod scripts with `guiHandleEventScript` and the same subscriptions receive events on the GUI path.

```text
guiHandleEvent(userParams, stateReadOnly, guiState, src, id, name, param) → any
```

## Return value (`proposalCreate`)

```text
{ errorMessages = { [localizedString] = true }, skipRender = boolean }
```

Same idea as `api.gui.fireGuiScriptEvent("", "company.lockPermits", …)`. **Add-only** — cannot override engine "not enough money".

## Affordability

No script in base sources implements fund checks; insufficient cash is **engine-native**. `api.cmd` has no pre-execution hook. `makeWorldBuildProposalCmd(..., ignoreErrors, ...)` is not a substitute for normal player builds.

## Permits

`proposalCreate` uses `getCompanyProgressionState` and `guiState.reservedCountPerType`; `proposalPrepareForApply` reserves counts; `proposalApply` clears them (`company.script.tl:559–585`).

## Swapping a construction's file by script

`api.engine.util.proposal` has two calls that return a `Proposal` for `makeWorldBuildProposalCmd(proposal, nil, ignoreErrors, playerInitiated)`. What a swapped town building is like afterwards: [../game-mechanics/buildings.md](../game-mechanics/buildings.md#placing-a-building-by-script).

- **`refreshConstruction(entity, file)` works on a town building with another type's file** (**game**, a home to a shop and a home to an industry building).
- **It drops the last extension of `file`, so pass `….con.lua`.** Given `….con`, the game logs `Refreshing construction: … for file …/c_com_l1_3x4_01`, finds no such resource (`Assertion '(iindex)>(-1)' failed`) and makes no proposal (**game**). Shipped missions pass `….con.lua` (missions 04, 06 and 08, `substitute_constructions` with `useRefreshFn`; **files**).
- **`createProposalReplaceConstruction(entity, params, file)` takes the `….con` name**: `landmark_requirements.tl` passes the name it has just looked up with `constructionRep.find` (**files**). On a town building it did not work on the two homes tried, even with cargo names; why is not known (**game**).
- **Cargo types in a construction's `params` are names, not ids.** For a town building `params.cargoTypes` is `{ { name, factor }, … }` and goes straight into the stock list (`townbuildingutil.lua`, **files**). `TOWN.cargoNeeds` holds ids, so convert with `api.res.cargoTypeRep.getName(id)`. With ids the replace call fails: `Value is not a string, but a number`, then `Error in createProposalReplaceConstruction` (**game**).
- **A failed call does not throw.** The type file says the replace call returns nil then. The error comes from the next call, `makeWorldBuildProposalCmd`: `Error decoding argument #2: The lua object can't be cast to desired type` (**game**). That is the missing proposal, not the nil context, which shipped scripts pass everywhere (**inferred**). The real cause is in the log lines just above it.
- **`proposal.makeProposalData(proposal).errorState` tells why a swap was refused** (**files**).
- **`refreshConstruction` has no argument for params** (**files**). A town building's stocks are made from `params.cargoTypes`, one input stock per entry (`townbuildingutil.lua`), and `makeTownUpdateCargoNeedsCmd(town, needs, true)` "updates all buildings immediately" (`cmd.d.tl`) (**files**). Sending a town the needs it already has gave each of four swapped buildings the town's cargo list and input stocks for its new type within a day; the town's own nearest building of that type kept its cargo list in all four (**game**, 2026-12-30, by Daniel). Other buildings were not compared.

## Changing a road by script

- No command sets a field of an existing street segment: a script builds the segment again (**files**). `api.engine.util.proposal.replaceSegment(segment)` makes the proposal for that.
- **What locks and unlocks an existing road** (**game**, 2027-01-02, one country road section with a lane config on both end nodes): take `made = replaceSegment(segment).proposal`, set `made.addedSegments[1].comp.roadDevelopmentLocked`, and send a new `SimpleProposal` whose `streetProposal` has `edgesToAdd = made.addedSegments`, `edgesToRemove = { segment }`, and `nodeConfigsToAdd` and `nodeConfigsToRemove` from `made`, with `makeWorldBuildProposalCmd(proposal, nil, false, false)`. The section kept its template and its two nodes, had no owner, and got a new entity id. One command took 3 to 4 ms.
- **A segment built by hand is refused when the end nodes' lane connections still name the old one** (**game**, 2027-01-02, all 147 tries): a `SegmentAndEntity` with `entity = -1` and no node configs. `makeWorldBuildProposalCmd` throws before anything is sent, and the log has `Assertion 'false && "lc.segment0 not found"' failed` and the same for `segment1`. That the unchanged `laneConnections` of the nodes are the cause is **inferred**; `replaceSegment` gives node configs that go with the new segment.
- **The component that `getComponent` returns is read only**: `cannot write to read only member 'roadDevelopmentLocked'` (**game**, 2027-01-02). The copy a `SegmentAndEntity` holds can be written (**game**).
- `BaseNodeConfig.userModifiedLaneConnections` is declared, but writing it on a new one throws `no writable member 'userModifiedLaneConnections'` (**game**, 2027-01-02).
- **The template's `initiallyLocked` locked nothing** (**game**, 2027-01-02): set at load on the six plain country road templates, none of a new map's 527 country road sections started locked, `replaceSegment`'s copy was not locked, and neither were two streets the player made country roads. It is documented as the lock's first value "when built by the player" (`type.d.tl`, **files**).
- Segments with objects on them (`BaseEdge.objects`: stops, signals) have not been rebuilt this way in game.
- `api.engine.getRevision(entity)` does not tell a rebuilt segment from the old one: the new entity had the old one's revision in one of three rebuilds (**game**, 2027-01-02).
- Two segments that share a node have to be changed one after the other, each proposal made after the command before it was sent, as the node's config names both (**inferred**). Commands a game script sends take effect at once (`cmd.d.tl`, **files**; from `handleEvent` the callback ran before `sendCommand` returned, **game**).
- No charge is expected with no build context and `playerInitiated` false (**inferred**). The balance changed by -168778 around one lock and by 0 around the unlock, with a loan running (**game**), so the lock's own cost is not known.
- A street the player made a country road with the road tool has no owner and no lock (**game**, 2027-01-02, two sections).

## A station needs a terminal

- **A construction with a station subconstruction that has no terminals crashes the game when placed** (**game**, 2026-12-28): `Assertion '!subconstruction.station->terminals.empty()' failed` (`create_proposal_data.cpp`).
- `industryutil.lua` adds a station subconstruction whenever the construction has a terminal list, even an empty one (**files**). `params.disableStation` skips it (**files**), and a depot and a market built that way place (**game**, 2026-12-28).
