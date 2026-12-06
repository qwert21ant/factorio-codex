-- can_place for the train network: a rail piece by its entity name (the
-- rail item, three for a curve) is checked where the rail grid puts it,
-- with its ends and tiles; adjacent and crossing rails are no batch
-- overlap; rolling stock with no rail under it says NO_RAIL (a native
-- 2.0.77 game refuses it there), and on a rail names the rail, the heading
-- it will face (nearer of the rail's two, ties clockwise, as the game did)
-- and the car it would couple to. build_layout rails lay a route's pieces
-- after the layout's entities.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path
local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end

_G.defines = { build_check_type = { manual = 1, ghost_revive = 2 }, rail_direction = { front = 0, back = 1 } }
local function rail_proto(name, count)
  return { name = name, type = name, tile_width = 2, tile_height = 2, collision_box = { left_top = { x = -1, y = -1 }, right_bottom = { x = 1, y = 1 } },
    items_to_place_this = { { name = "rail", count = count } } }
end
local straight = rail_proto("straight-rail", 1)
local loco = { name = "locomotive", type = "locomotive", tile_width = 2, tile_height = 6, supports_direction = false,
  collision_box = { left_top = { x = -0.6, y = -2.6 }, right_bottom = { x = 0.6, y = 2.6 } },
  items_to_place_this = { { name = "locomotive", count = 1 } } }
_G.prototypes = { item = { rail = { name = "rail", place_result = straight }, locomotive = { name = "locomotive", place_result = loco } },
  entity = { ["curved-rail-a"] = rail_proto("curved-rail-a", 3), ["straight-rail"] = straight, locomotive = loco } }

local force = { is_chunk_charted = function() return true end }
local standing = {}
local surface = {
  can_place_entity = function(p)
    if p.name == "locomotive" then
      for _, e in ipairs(standing) do if e.type == "straight-rail" and math.abs(e.position.y - p.position.y) < 1.5 then return true end end
      return false
    end
    return true
  end,
  find_entities_filtered = function(args)
    local out = {}
    for _, e in ipairs(standing) do
      local p = args.position
      if p and args.radius and (e.position.x - p.x) ^ 2 + (e.position.y - p.y) ^ 2 <= args.radius ^ 2 then
        local kinds = type(args.type) == "table" and args.type or { args.type }
        for _, k in ipairs(kinds) do if k == e.type then out[#out + 1] = e end end
      end
    end
    return out
  end,
}
local body = { valid = true, position = { x = 0, y = 10 }, surface = surface, force = force, name = "character" }
package.loaded["scripts.companion"] = { require_companion = function() return body end, get = function() return body end }
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
package.loaded["scripts.tasks"] = { active_summary = function() return nil end }
local spatial = require("scripts.spatial")

local r = spatial.can_place({ placements = {
  { item = "curved-rail-a", position = { x = 0, y = 0 }, direction = 0 },
  { item = "rail", position = { x = -30, y = -220 }, direction = 8 },
  { item = "rail", position = { x = 1, y = 3 }, direction = 0 },
  { item = "rail", position = { x = 1, y = 1 }, direction = 4 },
} }).results
check(r[1].can_place and r[1].entity == "curved-rail-a" and r[1].placed_by == "rail" and r[1].item_count == 3,
  "a curved rail is checked by its entity name and takes 3 rails")
check(r[1].position.x == 1 and r[1].position.y == 0 and r[1].position_warning.will_build_at.x == 1,
  "the check moves a piece onto the rail grid and says so")
check(r[2].position.x == -29 and r[2].position.y == -219 and r[2].direction == 0 and r[2].direction_warning ~= nil,
  "(-30, -220) facing 8 is the straight rail at (-29, -219) facing 0")
check(#r[1].rail_ends == 2 and r[1].tiles and #r[1].tiles > 0, "a rail result gives its ends and the tiles it crosses")
check(r[3].overlaps_batch == nil and r[4].overlaps_batch == nil, "joined and crossing rails are no batch overlap")

local off = spatial.can_place({ placements = { { item = "locomotive", position = { x = 0, y = 21 }, direction = 4 } } }).results[1]
check(off.can_place == false and off.code == "NO_RAIL" and off.reason:find("rail"), "a locomotive with no rail under it is NO_RAIL")

local rail = { valid = true, name = "straight-rail", type = "straight-rail", position = { x = 1, y = 1 }, direction = 4,
  get_rail_end = function(which) return { location = { position = { x = which == 0 and 2 or 0, y = 1 }, direction = which == 0 and 4 or 12 } } end }
local wagon = { valid = true, name = "cargo-wagon", type = "cargo-wagon", position = { x = 7.5, y = 1 }, train = { id = 5 } }
standing = { rail, wagon }
local on = spatial.can_place({ placements = { { item = "locomotive", position = { x = 0.5, y = 1 }, direction = 0 } } }).results[1]
check(on.can_place and on.on_rail.name == "straight-rail" and on.will_face == 4,
  "on an east-west rail, direction 0 faces east (ties go clockwise)")
local west = spatial.can_place({ placements = { { item = "locomotive", position = { x = 0.5, y = 1 }, direction = 8 } } }).results[1]
check(west.will_face == 12, "and direction 8 faces west")
check(on.couples_with and on.couples_with.name == "cargo-wagon" and on.couples_with.train == 5, "it names the car it would couple to")

-- Stops and signals: the heading they serve or govern, and their rail.
_G.prototypes.item["train-stop"] = { name = "train-stop", place_result = { name = "train-stop", type = "train-stop",
  tile_width = 2, tile_height = 2, collision_box = { left_top = { x = -0.5, y = -0.5 }, right_bottom = { x = 0.5, y = 0.5 } },
  items_to_place_this = { { name = "train-stop", count = 1 } } } }
_G.prototypes.item["rail-signal"] = { name = "rail-signal", place_result = { name = "rail-signal", type = "rail-signal",
  tile_width = 1, tile_height = 1, collision_box = { left_top = { x = -0.2, y = -0.2 }, right_bottom = { x = 0.2, y = 0.2 } },
  items_to_place_this = { { name = "rail-signal", count = 1 } } } }
local sr = spatial.can_place({ placements = {
  { item = "train-stop", position = { x = 1, y = 3 }, direction = 4 },
  { item = "train-stop", position = { x = 1, y = -1 }, direction = 4 },
  { item = "rail-signal", position = { x = 0.5, y = -0.5 }, direction = 4 } } }).results
check(sr[1].serves == 4 and sr[1].rail and sr[1].rail.position.y == 1, "a stop facing east south of an east-west track serves eastbound trains on that rail")
check(sr[2].rail == false and sr[2].rail_note:find("%(1, %-3%)"), "a stop on the wrong side says where its track must run")
check(sr[3].governs == 12 and sr[3].rail and sr[3].rail.name == "straight-rail", "a signal facing east governs westbound trains")

-- build_layout rails: the route's pieces join the entities, after them.
local layout = require("scripts.actions.build_layout")
local entities, rows = layout.with_rails({ anchor = { x = 10, y = 0 }, entities = {},
  rails = { { start = { dx = 0, dy = 1 }, direction = 4, segments = { { straight = 2 }, { turn = "right", degrees = 90 } } } } })
check(#entities == 6 and rows[1].pieces == 6 and rows[1].rails == 14 and rows[1].first_index == 0,
  "a layout's rail route becomes pieces with their bill")
check(entities[1].name == "straight-rail" and entities[1].dx == 1 and entities[1].dy == 1 and entities[3].name == "curved-rail-a",
  "pieces are offsets from the anchor on the rail grid")
local ok, err = pcall(layout.with_rails, { anchor = { x = 0, y = 0 }, entities = {},
  rails = { { start = { dx = 0, dy = 1 }, direction = 4, segments = { { to = { x = 9, y = 9 } } } } } })
check(not ok and tostring(err):find("RAIL_ROUTE"), "a route that cannot be laid fails RAIL_ROUTE")
local moved = layout.with_rails({ anchor = { x = 0, y = 0 }, entities = { { name = "rail", dx = 0, dy = 0, direction = 0 } } })
check(moved[1].dx == 1 and moved[1].dy == 1, "a layout's own rail entity is moved onto the grid")

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("ALL RAIL PLACEMENT TESTS PASSED")
