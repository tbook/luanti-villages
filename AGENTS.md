# Agent guide

Living Villages (`living_villages`) is a Luanti mod that extends the villagers in VoxeLibre
(game id `mineclone2`, version 0.92.3). It wraps VoxeLibre's villager entity definition from
`mobs_mc` rather than replacing it. Trades, professions, and bed-ownership metadata stay in
VoxeLibre's format, so removing the mod leaves a working world with one exception: the
pulpit is the mod's only node. Placed pulpits become unknown nodes and clerics who used one as
their jobsite lose it, so vanilla demotes them.

## Code map

| File | Role |
|------|------|
| `init.lua` | Entry point. Sets the villager model and textures, handles sleeping pose and waking, removes duplicate villagers, and installs the other modules into `mobs_mc:villager` |
| `cells.lua` | The one passability model (#161): which cells a villager may stand in, on and move between (`is_open`, `has_floor`, `can_stand`, `can_move`, the box checks, `has_head_room` for a villager on a bed top, `standing_position`). `common.lua`, `navigation.lua`, `fisherman.lua` and `diagnostic.lua` all ask it |
| `common.lua` | Shared helpers with no side effects: schedule stages, standing space, bed and jobsite lookups |
| `births.lua` | Bed-limited births. The cooldown is stored in bed metadata |
| `child_growth.lua` | Slow child growth (#177): advances VoxeLibre's `hornytimer` by a fraction per tick so a child takes `living_villages_child_grow_days` game days, and scales the child's rendered size with its age. No catch-up while unloaded |
| `navigation.lua` | Trips to beds, jobsites, and targets. `planner.lua` chooses every route, through the route queue (#163), and `follower.lua` walks it (#164). Its `get_staticdata` wrapper also keeps a walking villager in state `gowp` across the engine's block saves, which mcl_mobs would otherwise end (#195) |
| `follower.lua` | The route follower (#164): replaces `check_gowp` for routes the planner made (flagged by `follower.begin`), and for the cleric's walk inside the church (`church.lua`, #174). Walks cell centre to cell centre, turns on the spot, cuts a corner only along a line `cells.lua` says the body fits, works doors as a step, jumps rises (vanilla's `do_jump` is off on a followed walk: it only hopped in place, #194), lands a hop down past the lower waypoint without turning back (#186), arrives on the final cell. A villager no player is within 48 nodes of is suspended by mcl_mobs and cannot move, so the follower waits for a player instead of counting that as a stall (#201). When a villager makes no progress, is pushed off the route or is blocked by another villager it ends the walk with `_villages_follow_failed` and `navigation.lua` plans again (twice at most) |
| `planner.lua` | Limited A* search over walkable positions, including stairs and wooden doors. Calls `options.checkpoint` every few nodes so a search can pause |
| `route_queue.lua` | Time-sliced planning (#162): searches (the planner, the workstation search) run as coroutines from one round-robin queue under a per-step budget (`living_villages_route_budget_ms`). A villager waits in route status `planning` and stands still. Node cap is `living_villages_route_max_nodes`; `living_villages_route_range` is the minimum search box, which `navigation.lua` grows to cover the farthest target plus 16, up to 128 (#182) |
| `doors.lua` | Which edge of its cell a door's leaf lies on, and which entries and exits of the cell that leaves free |
| `farmer.lua` | Farmer visits to crops near a claimed composter |
| `fisherman.lua` | Water-based fisherman profession, the fishing loop, and the bobber and rod entities |
| `nitwit.lua` | Keeps nitwits from being demoted to unemployed by VoxeLibre's jobsite check |
| `keeper.lua` | Tavern keeper role, which is a butcher underneath and claims a jukebox, plus its menu and hours |
| `music.lua` | On holidays the keeper on duty plays the jukebox's disc (or the day's default record when it holds none) from dinner to close, started per player in hearing range (#187) |
| `tavern.lua` | The evening tavern visit and keeper takeover |
| `far_trips.lua` | Hides the bed from vanilla's `wandered_too_far` test (#216) while a villager has an errand (claimed jobsite at work, tavern, church, social, bell, the morning bell (#329)) more than 50 nodes from home; `init.lua` runs vanilla's `do_custom` through it |
| `wander.lua` | Replaces vanilla's aimless walk with short, checked straight legs that stop short of walls |
| `seat.lua` | Chair reservation and the sitting pose, for dinner tables and church pews |
| `meal.lua` | Serving and eating dinner on plates, and the `living_villages:meal` display entity; also serves player diners (#19) |
| `player_meals.lua` | Players eat in taverns (#19): a player sitting (found by watching `mcl_cozy.players`, since mcl_decor chairs hold `mcl_cozy.sit` by value) on a chair at a table within a tavern whose keeper is on duty is served through `meal.lua`'s loop as a diner table. Each bite feeds through `mcl_hunger` (3 hunger, 1.5 saturation per meal, none when full); one meal per player per tavern per game day, in memory. `living_villages_player_meals` turns it off. Logs one `[living_villages] player meal` line per change of state (why it does or does not serve), and `/living_villages_meal` (server priv) says the same for the chair you sit on |
| `tavern_schematic.lua` | Furnishes newly generated taverns by editing the stock schematic in memory |
| `cleric.lua` | Clerics claim free pulpits through the same node metadata vanilla uses and work there |
| `pulpit.lua` | The `living_villages:pulpit` node, a lectern clone that is no profession's jobsite |
| `church.lua` | The holiday church service: villagers take pews or stand at the back, and the cleric stands at the pulpit. The social stage after it (#327) keeps them about the church in anchored `wander.lua` legs within 12 nodes of the pulpit |
| `bell.lua` | The holiday bell gathering: eligible traders open market stalls through the shared seller controller; browsers walk to the bell and drift about it in anchored `wander.lua` legs within 14 nodes |
| `market_site.lua` | Market stall layout, bounded site search, and expiring reservations shared by sellers |
| `market_props.lua` | Places, tags, leases, packs, and recovers ordinary table and item-frame stall props; loaded once at normal mod load |
| `market.lua` | Profession goods and the seller session controller used by `bell.lua`; saves only the per-day stock guard and keeps live routes/leases transient |
| `flock.lua` | Shepherds herd sheep (#215): up to `living_villages_flock_size` ordinary `mobs_mc:sheep` per shepherd with a claimed loom, marked `_villages_shepherd` = the villager id and re-found by scanning. They follow it in the putter and work stages when it is out of doors, and are left to graze otherwise. In the work stage the shepherd walks between grazing stops about the bell (or its loom; out in the field it walks the countryside, #243/#249: stops 15 to `living_villages_flock_range` (30) beyond the farthest door or bed (up to 4 scan passes per bell over the loaded part of the box, 45-60 from the bell if no building is seen), about 10 from the last, 20-30 s at each, normal pace; bounded by the loom (90), not the bed, which `far_trips.lua` hides from vanilla's 50; near stops if that leaves no room; before the work stage ends by 1.5 walks home + 20 real seconds (60-180 s, scaled by `time_speed`) no new stop starts and a shepherd out in the field goes back to the loom (#249, #252). `common.activity_override` answers `herd` for vanilla's `get_activity` while it is out, so `do_work` does not pull it back; field stops are up to 6 above or below the bell, and only a few spread candidates per 16x16 tile are tried, so the search spans the radius. A shepherd that dies, loses its loom/profession (30 s grace) or has its flock lowered has the sheep it lets go removed once no player is within 24 (`_villages_remove`, saved on the sheep; named, tamed or bred sheep are only released), and a villager that loads with a flock record but no longer a shepherd releases too. Sheep steering is a per-step walk while pulled, 1 Hz decisions in the shepherd's `do_custom`, and nothing when no player is within mob range |
| `well.lua` | Morning at the well (#11): finds wells by shape (a walled 2x2 of `mcl_core:water_source` on a plinth, standing cells on the level below; one cached scan per 16-node grid cell, not per tick), and in the Putter stage lets some idle adults walk there (cap 3 at once, one roll per day, `living_villages_well_hangout`) and drift about it in anchored `wander.lua` legs (`max_y` keeps them off the rim) for 25-50 s. Gives a well up after a failed walk like the church |
| `bell_hangout.lua` | Morning at the bell (#329): in the Putter stage some idle adults walk to the nearest bell within 42 nodes of their bed (none in reach: putter as usual) and drift about it in anchored `wander.lua` legs, with `bell.lua`'s spots, for 25-50 s. Same roll, cap 3 and walk rules as `well.lua`, `living_villages_bell_hangout`. A villager goes to the well or the bell on a morning, not both (`common.lua`'s morning claim, saved with the villager). `far_trips.lua` keeps vanilla from sending it home while it is out there |
| `child_follow.lua` | Children follow an adult (#92): from waking until the Home stage a child (nitwits too) picks a loaded adult within 16 nodes (not asleep or bound for bed, within 40 of the child's bed) and, when more than 6 away, walks to it with a planned trip at run speed (`_villages_hurry`, read by `follower.lua`); near it, it sets an anchored `wander.lua` leg area about the adult (radius 5, moves with it, `run_chance` makes some legs run). Re-picks every 60-120 s preferring another adult, and at once when the adult is lost; a failed trip backs off (5 s doubling) and the second gives that adult up for 2 min. No adult: anchor about the bed, or, indoors (a node over its head), a trip to a spot outside first. Takes no reservations, so the bell, tavern and church need no special case. Ends at bedtime and on growing up. Nothing saved. `living_villages_child_follow`. Installed after `conversation.lua`, before `wander.lua` |
| `conversation.lua` | Villagers converse (#242): two or three standing, free adult villagers within 5 nodes of each other (putter, social, bell and tavern stages, with line of sight; at the well or bell once arrived; a tavern guest only standing inside once arrived, never seated, eating or serving; never market sellers at their stalls or trading) now and then stop and face one another for 8-25 s, in place, then go on. Villagers between anchored wander legs about the well, bell or church count as idle and have their legs stopped. Logs each group and, every 10 min (`living_villages_conversation_report`), counts of rolls and why they did not start one. Holds like `church.lua` (`order = "stand"` every tick, `do_custom` returns false, yaw toward the others' mean position), leaves the moment a route, trade, seat, walk or stage change takes a member, 60-150 s cooldown, `living_villages_conversation`. Nothing saved. Installed after `well.lua`, before `wander.lua` |
| `church_site.lua` | Makes the church the first building a new village places, so most villages have one |
| `church_schematic.lua` | Furnishes newly generated churches with a pulpit and chairs, by editing the stock schematic in memory |
| `belltower_schematic.lua` | Raises newly generated belltowers one block (#150): stock bottom layer is open air round four posts, so the tower digs a pit and the bell looks sunk. Adds a floor layer under the stock one, by editing the stock schematic in memory |
| `paths.lua` | Natural paths (#12): counts villager steps per grass block, turns heavily walked ones into `mcl_core:grass_path`, and reverts faded ones. The thresholds are settings, still to be tuned on real villages |
| `loomless_house.lua` | About half the small houses are generated without their loom (#223), chosen per building by a hash of position and world seed (`living_villages_loomless_house_chance`). A per-building `settlements.place_schematics` wrapper like `ground_layer.lua`, composes with it in either order |
| `library_schematic.lua` | Furnishes newly generated libraries with a lectern, the librarian's jobsite, by editing the stock schematic in memory (#152) |
| `floor_guard.lua` | Undoes Luanti 5.17's collision snapping a villager through its floor after a long server step |
| `diagnostic.lua` | Read-only Lookup Tool inspector for privileged players |
| `village_terrain.lua` | Shared pieces for the village terrain work (#133): village area, one-pass height lookup, emerge-first, column writes, and the installer that replaces `mcl_villages` generator steps. The `living_villages_smooth_villages` setting turns it off. Overhangs (#209): `heights` flags a surface that is a slab at most 6 thick over 4+ air (`overhang`, `is_overhang`) and records its lowest solid node (`crust_bottom`); smoothing leaves such a column outside the footprints alone, except that the town-boundary pass grades one whose underside is at or below ground minus 1 (#347), `site_planner.lua` rejects sites sampled on one, and `fill_below` fills only down to ground within 20 and stops at unloaded nodes. Growth (#214, #224): `is_growth` (bamboo, cactus, sugar cane: stalks), `take_decor`/`put_decor` move a plant with the surface and clear any stalk over it, and `fill_below` fills through a stalk |
| `site_planner.lua` | Replaces `settlements.create_site_plan` with a planner that approves only level sites (#139): footprint spread, neighbor floor difference, no water, rounded-up average floor, at least 8 buildings, church reserved first. Also the `/living_villages_plan` dry run. Install it after `church_site.lua` |
| `village_fragments.lua` | Fragment cleanup (#141, #232): `scan_structures` finds foreign structures (non-ground-content, non-natural nodes) in one VoxelManip pass for `site_planner.lua` to avoid, and `clear_trees` removes whole trees (flood fill, capped), then a follow-up pass over the zone plus 12 nodes removes what a clipped fill leaves in the air: floating trunk pieces, leaves with no trunk within 6, loose cocoa pods and unsupported vines (it skips what touches a structure or an unloaded node), bamboo/cactus/cane stalks and the vines hanging on removed nodes and double-plant tops left on removed leaves (#224, #225) for the #140 terraform replacement to call before smoothing |
| `village_smoothing.lua` | Replaces `settlements.terraform` (#140): loads the area synchronously, clears trees via `village_fragments.lua`, then smooths ground around pads (footprint plus yard): the skirt keeps its height unless `limit_slope` (#235) must move it, within the cap, so that no skirt column is left more than a block off a yard or the untouched ground where its range allows (bounds from the fixed columns by bucket-queue Dijkstra, nearest sources win where they conflict, then a 1-Lipschitz smoothing). The planning half (`targets`) is pure. Falls back to vanilla terraform if the area won't load |
| `ground_layer.lua` | Sand and red sand villages (#151): places a building from a variant whose dirt ground layer is the grass node, which VoxeLibre's own swap turns into the surface material. Wraps `settlements.place_schematics`; install after every module that edits a building's schematic (`tavern_schematic.lua`, `church_schematic.lua`, `library_schematic.lua`, `belltower_schematic.lua` if present) |
| `village_holes.lua` | Holes and cliffs (#142, #155): a pure, raise-only plan over a height grid (priority-flood fill of every depression to its spill level, then cascading ramps over cliffs within `living_villages_cliff_rise`), with yards, structures, water and the ground beside it left alone, then the writer, which moves plants and snow layers with the surface |
| `village_index.lua` | `/living_villages_goto` testing command and the list of generated villages |
| `tests/*.lua` | Standalone tests, one per module, that stub the engine. `tests/fixtures/` holds data extracted from VoxeLibre, such as the stock church |
| `tests/stock_buildings.lua` | Reachability test (#159): every stock village building, at four rotations with doors shut and open, on road ground and with a one-block step in the ground all round, must let a villager in to each bed, jobsite, jukebox, dinner seat, pew and cleric place and out from each room, by `navigation.lua`'s real `gopath` with the engine's pathfinder stubbed out. `tests/support/stock_world.lua` builds the stub map from `tests/fixtures/buildings/`, `stock_scene.lua` places a building in it, `stock_check.lua` holds the route rules and the known-failure bookkeeping; `tests/support/stock_buildings_known.lua` lists the cases that fail today, with reasons, and a fix removes its entry |
| `tests/stock_church.lua` | The stock church's service walks (#159) through `church.lua`'s `do_custom` in the same scenes: members to pews and back-of-church places, the cleric to the pulpit from the door and every floor cell. The follower is given each route and put on each waypoint, so this checks route choice and arrival, not walking. Known failures in `tests/support/stock_church_known.lua` |
| `docs/navigation-scenarios.md` | Manual in-game test scenarios |
| `docs/village-test-seeds.md` | Test seeds for the village terrain work (#133): seed, chunk, what each exercises, and the vanilla baseline numbers |
| `tools/extract_schematics/` | Regenerates `tests/fixtures/buildings/` (the stock schematics and the definitions of the nodes in them) from the installed VoxeLibre in a headless server. Rerun it when the supported VoxeLibre version changes. Not loaded by the mod |
| `tools/lv_probe/` | Headless village probe: generates a seed's villages on a throwaway world and measures them. `LV_PROBE_FLOCK=1` (with `--with-mod`; `LV_PROBE_FLOCK_EXTRA=N` adds N synthetic shepherds) runs the shepherds' day instead (#215): work, tavern, putter, work and a pretend player moved away, logging each shepherd's flock distances and the cost of the `do_custom` calls. `LV_PROBE_CENSUS=SECONDS` (with `--with-mod`) adds a jobsite census per village (#217): who holds which workstation. Every result also carries a plant census (`natural.plants`, `after.plants`, #214/#224: buried or floating plants and stalks, dirt on bamboo, plants in holes, unsupported vines). Not loaded by the mod. See its README |
| `tools/lv_trips/` | Headless trip probe (#160): clones a real world and records whether villagers' trips arrive. `run.sh` measures the checkout it is in (or `--mod-dir`), so run it from a worktree for a PR's before/after numbers; `compare.sh` diffs two runs; `--spot START:BED` follows one villager from a chosen start to its bed and logs it every step (#195); with `--stages NAME` (hour), `--goto X,Y,Z` (another goal), `--far SECONDS` (keep vanilla's freezing of mobs no player is near, #201), `--jump FROM:TO` (a stage change under every villager at once, #202) and `--build FILE.lua` (edit the clone first, e.g. `builds/stairs.lua`) it also serves stair and church cases. `tools/probe_common.sh` (shared with `lv_probe`) finds the user directory, stages the mod, claims a free port. Not loaded by the mod. See its README |

## Testing

```sh
for t in tests/*.lua; do lua5.1 "$t"; done   # CI uses Lua 5.1; any newer lua also runs them
```

Each test file stubs the parts of `minetest`/`core` that it needs and `dofile`s the module under
test. Add or extend the matching test when you change behavior. CI
(`.github/workflows/lua-tests.yml`) runs a syntax check on every `*.lua` file and then runs
every test.

## Conventions

- Target the Lua 5.1 / LuaJIT language level. Indent with tabs. Each file starts with
  `local core = minetest`.
- Load modules with `dofile(core.get_modpath("living_villages") .. "/x.lua")`. Entity
  registrations, including those in `fisherman.lua` and `meal.lua`, have to run during the mod's
  normal load, not inside `register_on_mods_loaded`. This is because `register_entity` checks
  the current mod name.
- Registered names such as entities, formspecs, and LBMs, along with media file names, use the
  `living_villages` prefix. Log lines start with `[living_villages]`.
- **Don't rename saved state.** The `_villages_*` fields on villager entities and the
  `villages_last_birth` bed metadata key are saved in players' worlds. They kept their old names
  when the mod was renamed, and renaming them now would silently reset those villagers.
- Header comments explain why a module exists and refer to GitHub issues as `#NN`. Keep
  comments about as dense as the code around them.
- Work out visual constants such as poses, offsets, and attachment points from the model and
  asset data (`models/living_villages_villager.b3d`). Don't find them by trial and error.
- The keeper depends on VoxeLibre's `get_activity` global. If an upstream change removes it,
  the mod logs a warning and villagers fall back to the default schedule. Handle that case
  whenever you touch the schedule.
- Read VoxeLibre's own source (`mods/ENTITIES/mobs_mc/villager.lua`, `mcl_mobs`) before
  changing any behavior this mod wraps.

## Git

Work on feature branches named `feature/<issue>-<slug>` and merge into `main` with PRs.
