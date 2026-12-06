-- The text map of an area (map_render.lua): two characters a tile, belts by
-- direction, underground ends, a splitter over both tiles, inserters by kind
-- with the way they move items, poles by kind, machines over their footprint
-- with a number, chests, ghosts and unknowns, labelled axes and a legend of
-- only the glyphs used; the area is bounded and charted.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
local mock = dofile(here .. "/factorio_api_mock.lua")
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name)
  print((ok and "ok   " or "FAIL ") .. name)
  if not ok then failures = failures + 1 end
end

local body
package.loaded["scripts.companion"] = {}
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
_G.defines = { inventory = { fuel = 1, chest = 1 }, entity_status = {} }
_G.game = { tick = 700 }
_G.storage = {}

local uncharted = {}
local force = mock.force({ is_chunk_charted = function(_, chunk) return not uncharted[chunk.x .. "," .. chunk.y] end })
local world, queries, water = {}, 0, {}
local function typed(filter, e)
  if filter.force and e.force ~= filter.force then return false end
  if filter.type == nil then return true end
  local types = type(filter.type) == "table" and filter.type or { filter.type }
  for _, t in ipairs(types) do if t == e.type then return true end end
  return false
end
local surface = mock.surface({
  index = 1, name = "nauvis",
  find_entities_filtered = function(filter)
    queries = queries + 1
    local a, found = filter.area, {}
    for _, e in ipairs(world) do
      local box = e.bounding_box
      if typed(filter, e) and box.left_top.x < a.right_bottom.x and box.right_bottom.x > a.left_top.x
        and box.left_top.y < a.right_bottom.y and box.right_bottom.y > a.left_top.y then
        found[#found + 1] = e
      end
    end
    return found
  end,
  find_tiles_filtered = function(filter)
    assert(filter.collision_mask == "water_tile", "liquid tiles are read by their collision layer")
    local a, found = filter.area, {}
    for _, tile in ipairs(water) do
      local p = tile.position
      if p.x >= a.left_top.x and p.x < a.right_bottom.x and p.y >= a.left_top.y and p.y < a.right_bottom.y then
        found[#found + 1] = tile
      end
    end
    return found
  end,
})

local units = 0
-- An entity whose box covers w x h tiles from tile (x, y).
local neutral = mock.force({ is_chunk_charted = function() return true end })
local function put(name, kind, x, y, w, h, extra)
  units = units + 1
  local values = { valid = true, name = name, type = kind, force = (extra and extra.force) or force, surface = surface, unit_number = units,
    position = { x = x + w / 2, y = y + h / 2 }, direction = 0,
    bounding_box = { left_top = { x = x + 0.15, y = y + 0.15 }, right_bottom = { x = x + w - 0.15, y = y + h - 0.15 } } }
  for k, v in pairs(extra or {}) do values[k] = v end
  local e = mock.entity(values)
  world[#world + 1] = e
  return e
end

put("transport-belt", "transport-belt", 0, 0, 1, 1, { direction = 4 })
put("transport-belt", "transport-belt", 1, 0, 1, 1, { direction = 4 })
put("underground-belt", "underground-belt", 2, 0, 1, 1, { direction = 4, belt_to_ground_type = "input" })
put("underground-belt", "underground-belt", 5, 0, 1, 1, { direction = 4, belt_to_ground_type = "output" })
put("fast-transport-belt", "transport-belt", 6, 0, 1, 1, { direction = 4 })
put("splitter", "splitter", 7, 0, 1, 2, { direction = 4 })
put("inserter", "inserter", 1, 1, 1, 1, { pickup_position = { x = 1.5, y = 2.5 }, drop_position = { x = 1.5, y = 0.7 } })
put("long-handed-inserter", "inserter", 2, 1, 1, 1, { pickup_position = { x = 0.5, y = 1.5 }, drop_position = { x = 4.5, y = 1.5 } })
put("small-electric-pole", "electric-pole", 4, 1, 1, 1)
put("transport-belt", "transport-belt", 5, 1, 1, 1, { direction = 8 })
put("transport-belt", "transport-belt", 6, 1, 1, 1, { direction = 12 })
put("stone-furnace", "furnace", 0, 2, 2, 2, { get_recipe = function() return { name = "iron-plate" } end })
put("assembling-machine-1", "assembling-machine", 3, 2, 3, 3, { get_recipe = function() return { name = "iron-gear-wheel" } end })
put("entity-ghost", "entity-ghost", 6, 2, 1, 1, { ghost_name = "inserter" })
put("small-lamp", "lamp", 7, 2, 1, 1)
put("iron-chest", "container", 7, 3, 1, 1)
put("big-electric-pole", "electric-pole", 8, 2, 2, 2)

body = mock.entity({ valid = true, position = { x = 0, y = 0 }, surface = surface, force = force })
local jobs = require("scripts.jobs")
local map_render = require("scripts.map_render")

local map = jobs.run_now(map_render.job, { area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 9, y = 4 } } })
if os.getenv("SHOW_MAP") then
  print(table.concat(map.lines, "\n"))
  for k, v in pairs(map.legend) do print(string.format("%q = %s", k, v)) end
end
local expected = {
  "x      0",
  "     y 0 1 2 3 4 5 6 7 8 ",
  "     0 > > i>. . o>> S>. ",
  "     1 . n^L>. p v < S>. ",
  "     2 F1F1. A2A2A2g ? B ",
  "     3 F1F1. A2A2A2. C B ",
}
local same = #map.lines == #expected
for i, line in ipairs(expected) do if map.lines[i] ~= line then same = false end end
check(same, "the grid: belts, undergrounds, a splitter, inserters, poles, machines, a ghost, a chest, unknown")
check(map.width == 9 and map.height == 4 and map.area.left_top.x == 0 and map.area.right_bottom.y == 4,
  "the area and its size in tiles")
check(map.legend["i>"]:find("entrance", 1, true) and map.legend["o>"]:find("exit", 1, true)
  and map.legend["n^"]:find("pickup side to its drop side", 1, true) and map.legend["L>"]:find("long-handed", 1, true)
  and map.legend["> "]:find("fast-transport-belt", 1, true) and map.legend["> "]:find("east", 1, true)
  and map.legend["F#"]:find("furnace", 1, true) and map.legend["A#"]:find("assembling-machine-1", 1, true)
  and map.legend["g "]:find("inserter", 1, true) and map.legend["? "]:find("small-lamp", 1, true)
  and map.legend[". "] and map.legend["B "]:find("big electric pole", 1, true) and map.legend["B#"] == nil,
  "the legend names each glyph used, with the entity names behind it")
check(#map.machines == 2 and map.machines[1].glyph == "F1" and map.machines[1].recipe == "iron-plate"
  and map.machines[2].glyph == "A2" and map.machines[2].recipe == "iron-gear-wheel",
  "machines lists each numbered machine with its recipe")
check(map.lines[5]:sub(-2) == "B " and map.lines[6]:sub(-2) == "B ",
  "an entity reaching past the area is drawn where it covers it")

local negative = jobs.run_now(map_render.job, { area = { left_top = { x = -12, y = -1 }, right_bottom = { x = 1, y = 1 } } })
check(negative.lines[1] == "x      -12 -10                 0"
  and negative.lines[2] == "     y 2 1 0 9 8 7 6 5 4 3 2 1 0 ",
  "the x axis names the first column and every tenth one; the second row gives the last digit")
check(negative.lines[3]:sub(1, 7) == "    -1 " and negative.lines[4]:sub(1, 7) == "     0 ", "rows are labelled with y")

local too_big = pcall(jobs.run_now, map_render.job, { area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 65, y = 10 } } })
check(not too_big, "an area wider than 64 tiles is refused")
uncharted["0,0"] = true
local hidden = pcall(jobs.run_now, map_render.job, { area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 9, y = 4 } } })
check(not hidden, "an area reaching uncharted land is refused")
uncharted["0,0"] = nil
local missing = pcall(jobs.run_now, map_render.job, {})
check(not missing, "an area is required")

local full = jobs.run_now(map_render.job, { area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 64, y = 64 } } })
check(#full.lines == 66 and #full.lines[3] <= 7 + 128, "a 64 x 64 map is 64 rows under two axis rows")

check(full.layers[1] == "entities" and #full.layers == 1 and full.resources == nil and full.terrain == nil,
  "the default layer is the entities alone, with no terrain or resource data")

-- Terrain and resources in a fresh area (x 20..26, y 0..3): coal under a
-- furnace and beside it, crude oil by yield, water under nothing and a
-- cliff, a tree and a rock.
local oil = mock.entity_prototype({ infinite_resource = true, normal_resource_amount = 300000 })
local ore = mock.entity_prototype({ infinite_resource = false })
for _, cell in ipairs({ { 20, 0, 800 }, { 21, 0, 4000 }, { 22, 0, 12000 }, { 23, 0, 30000 }, { 20, 1, 900 }, { 21, 1, 950 } }) do
  put("coal", "resource", cell[1], cell[2], 1, 1, { force = neutral, amount = cell[3], prototype = ore })
end
put("crude-oil", "resource", 24, 2, 1, 1, { force = neutral, amount = 450000, prototype = oil })
put("stone-furnace", "furnace", 20, 0, 2, 2, { get_recipe = function() return nil end })
put("cliff", "cliff", 25, 0, 1, 2, { force = neutral })
put("tree-01", "tree", 20, 2, 1, 1, { force = neutral })
put("huge-rock", "simple-entity", 21, 2, 1, 1, { force = neutral })
put("tree-02", "tree", 23, 0, 1, 1, { force = neutral })
water[#water + 1] = mock.tile({ position = { x = 22, y = 3 }, name = "water" })
water[#water + 1] = mock.tile({ position = { x = 23, y = 3 }, name = "deepwater" })
water[#water + 1] = mock.tile({ position = { x = 25, y = 3 }, name = "water" })
local area = { left_top = { x = 20, y = 0 }, right_bottom = { x = 26, y = 4 } }
local layered = jobs.run_now(map_render.job, { area = area, layers = { "entities", "terrain", "resources" } })
if os.getenv("SHOW_MAP") then
  print(table.concat(layered.lines, "\n"))
  for k, v in pairs(layered.legend) do print(string.format("%q = %s", k, v)) end
end
local want = {
  "     0 F1F1k3k4. % ",
  "     1 F1F1. . . % ",
  "     2 t r . . w3. ",
  "     3 . . ~ ~ . ~ ",
}
local same_layers = true
for i, line in ipairs(want) do if layered.lines[i + 2] ~= line then same_layers = false end end
check(same_layers, "an entity hides what lies under it; a cliff, a resource by level, a rock, a tree and liquid show")
local coal, crude
for _, row in ipairs(layered.resources) do
  if row.name == "coal" then coal = row elseif row.name == "crude-oil" then crude = row end
end
check(coal and coal.tiles == 6 and coal.amount == 48650 and coal.covered == 4 and coal.glyph == "k",
  "resources give each resource's tiles, total, letter and the tiles a building covers")
local runs = coal and coal.runs or {}
check(#runs == 2 and runs[1].x == 20 and runs[1].y == 0 and #runs[1].amounts == 4 and runs[1].amounts[4] == 30000
  and runs[2].x == 20 and runs[2].y == 1 and runs[2].amounts[2] == 950,
  "exact amounts come in row runs, also under the furnace")
check(crude and crude.infinite and crude.amount == 450000 and layered.legend["w#"]:find("yield", 1, true)
  and layered.legend["k#"]:find("1 under 1000", 1, true) and layered.legend["k#"]:find("coal", 1, true),
  "an infinite resource is levelled by yield; the legend gives the level bounds")
local t = layered.terrain
check(t and t.liquid.tiles == 3 and t.liquid.names.water == 2 and t.liquid.names.deepwater == 1
  and #t.liquid.runs == 2 and t.liquid.runs[1].x == 22 and t.liquid.runs[1].length == 2
  and t.cliffs.count == 1 and t.cliffs.positions[1].x == 25.5 and t.trees == 2 and t.rocks == 1,
  "terrain lists liquid tiles by name and in runs, cliffs, trees and rocks")
check(layered.legend["~ "]:find("deepwater", 1, true) and layered.legend["% "]:find("cliff", 1, true)
  and layered.legend["t "]:find("tree-01", 1, true) and layered.legend["r "]:find("huge-rock", 1, true),
  "the legend names the terrain glyphs with what is behind them")
local resources_only = jobs.run_now(map_render.job, { area = area, layers = { "resources" } })
check(resources_only.lines[3] == "     0 k1k2k3k4. . " and resources_only.terrain == nil
  and resources_only.machines[1] == nil, "without entities the resource under a building shows")
local bad = pcall(jobs.run_now, map_render.job, { area = area, layers = { "water" } })
check(not bad, "an unknown layer is refused")

mock.assert_clean()
os.exit(failures == 0 and 0 or 1)
