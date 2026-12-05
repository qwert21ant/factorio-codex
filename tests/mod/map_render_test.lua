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
local world, queries = {}, 0
local surface = mock.surface({
  index = 1, name = "nauvis",
  find_entities_filtered = function(filter)
    queries = queries + 1
    local a, found = filter.area, {}
    for _, e in ipairs(world) do
      local box = e.bounding_box
      if box.left_top.x < a.right_bottom.x and box.right_bottom.x > a.left_top.x
        and box.left_top.y < a.right_bottom.y and box.right_bottom.y > a.left_top.y then
        found[#found + 1] = e
      end
    end
    return found
  end,
})

local units = 0
-- An entity whose box covers w x h tiles from tile (x, y).
local function put(name, kind, x, y, w, h, extra)
  units = units + 1
  local values = { valid = true, name = name, type = kind, force = force, surface = surface, unit_number = units,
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

mock.assert_clean()
os.exit(failures == 0 and 0 or 1)
