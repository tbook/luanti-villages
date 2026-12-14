# Village destination API, version 1

`living_villages.villages` provides settlement facts for road planners. It has
no dependency on Roads. The table is available after Living Villages loads;
`version` is `1`.

```lua
local villages = living_villages.villages
local result, err = villages.nearby({x = 0, y = 10, z = 0}, 256, 20)
if result then
    for _, village in ipairs(result.records) do
        local current = villages.get(village.id)
        -- Use current.bell as a bearing and survey an arrival outside the
        -- building exclusions. Honor result.truncated when searching further.
    end
end
```

`nearby(pos, radius, limit)` finds records by horizontal distance to their bell,
nearest first, breaking ties by ID. Coordinates must be finite and within
-31000..31000, radius must be 0..512 nodes, and limit an integer from 1 to 50.
Invalid inputs return `nil, "invalid query"`. Success returns `{records = {...},
truncated = boolean}`. The function examines at most 25 spatial buckets, each
with at most 128 records. A full bucket retains its first 128 IDs and marks
itself overflowed; any query touching it reports truncation even when fewer than
`limit` records match. Thus a truncated query is not a complete list, and a
record in an overflowed bucket may only be available by ID. Limits are also
published as `max_radius` and `max_results`.

`get(id)` returns a fresh record or nil. IDs are opaque strings stable across
repeated registration and restart, scoped to the world. `revision` starts at 1
and increases when the published bell or building bounds change. Consumers can
store the ID and revision and call `get` to detect changes. Records and lookup
buckets persist in mod storage. There is no reconstruction of earlier villages:
the old `/living_villages_goto` index stores schematic origins and lacks the
plan and bell position, so its entries are not destination records.

A record contains `id`, `revision`, `bell` (actual node coordinates),
`tower_origin` (schematic corner), `extent`, and `buildings`. Each building has
a `name` and `bounds` with inclusive `minp` and `maxp` coordinates. Bounds use
the rotated schematic footprint, extend 20 nodes below its base for supports,
and extend above it to include schematic height and generator clearance. Treat
each entire bound as reserved. `extent` is a broad enclosing box with ten nodes
of horizontal margin; it is **not** a building exclusion. Roads should survey
terrain and choose and validate their own arrival at the village edge or a
building frontage; no entrance or route to the bell is guaranteed.

A record is published only when the belltower placement callback runs and the
expected bell node is present. Terrain and path writers have been invoked by
then, but other buildings may still be waiting for placement. Roads must honor
all recorded building bounds even when the buildings have not appeared yet.
If the tower callback never runs, the bell is absent, or the plan or schematic
cannot be interpreted, no destination record is published. A shutdown before
publication does not create a partial record. Publication does not track later
player edits or removal of buildings or the bell.
