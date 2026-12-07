-- The directions an entity can face (directions.lua), what describe_prototype
-- tells of them with its slots, item stack and fluid ports, and can_place's
-- warning when the game would build facing another way than asked.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end

local asked = {}
local surface = { can_place_entity = function(p) asked[#asked + 1] = p.direction; return true end }
local body = { valid = true, position = { x = 0, y = 0 }, surface = surface,
  force = { recipes = {}, is_chunk_charted = function() return true end } }
package.loaded["scripts.companion"] = { require_companion = function() return body end, get = function() return body end }
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
package.loaded["scripts.tasks"] = { active_summary = function() return nil end }
_G.defines = { build_check_type = { manual = 1, ghost_revive = 5 },
  inventory = { chest = 1, furnace_source = 2, furnace_result = 3, lab_input = 2, turret_ammo = 1 } }

local function proto(values)
  values.collision_box = values.collision_box or { left_top = { x = -0.4, y = -0.4 }, right_bottom = { x = 0.4, y = 0.4 } }
  local flags = values.flags or {}
  values.has_flag = function(flag) return flags[flag] == true end
  return values
end
local engine = proto({ name = "steam-engine", type = "generator", supports_direction = true,
  collision_box = { left_top = { x = -1.35, y = -2.35 }, right_bottom = { x = 1.35, y = 2.35 } },
  fluidbox_prototypes = { { index = 1, production_type = "input-output", filter = { name = "steam" }, pipe_connections = {
    { connection_type = "normal", direction = 0, flow_direction = "input-output",
      positions = { { x = 0, y = -2 }, { x = 2, y = 0 }, { x = 0, y = 2 }, { x = -2, y = 0 } } },
    { connection_type = "normal", direction = 8, flow_direction = "input-output",
      positions = { { x = 0, y = 2 }, { x = -2, y = 0 }, { x = 0, y = -2 }, { x = 2, y = 0 } } } } } } })
local boiler = proto({ name = "boiler", type = "boiler", supports_direction = true,
  burner_prototype = { fuel_categories = { chemical = true }, fuel_inventory_size = 1, burnt_inventory_size = 0 },
  fluidbox_prototypes = { { index = 1, production_type = "input-output", pipe_connections = {
    { connection_type = "normal", direction = 12, flow_direction = "input-output", positions = { { x = -1.5, y = 0.5 } } },
    { connection_type = "normal", direction = 4, flow_direction = "input-output", positions = { { x = 1.5, y = 0.5 } } } } },
    { index = 2, production_type = "output", pipe_connections = {
    { connection_type = "normal", direction = 0, flow_direction = "output", positions = { { x = 0, y = -1 } } } } } } })
local chest = proto({ name = "iron-chest", type = "container", supports_direction = false,
  get_inventory_size = function(index) return index == 1 and 32 or nil end })
local furnace = proto({ name = "electric-furnace", type = "furnace", supports_direction = false, module_inventory_size = 2,
  get_inventory_size = function(index) return ({ [2] = 1, [3] = 1 })[index] end })
local inserter = proto({ name = "inserter", type = "inserter", supports_direction = true })
local rail = proto({ name = "straight-rail", type = "straight-rail", supports_direction = true,
  flags = { ["building-direction-8-way"] = true } })
local unturnable = proto({ name = "lamp", type = "lamp", supports_direction = true, flags = { ["not-rotatable"] = true } })
local tank = proto({ name = "storage-tank", type = "storage-tank", supports_direction = true })
local underground = proto({ name = "underground-belt", type = "underground-belt", supports_direction = true,
  max_underground_distance = 5, belt_speed = 0.03125 })
_G.prototypes = { item = {
  ["steam-engine"] = { name = "steam-engine", stack_size = 10, place_result = engine },
  boiler = { name = "boiler", stack_size = 50, place_result = boiler },
  ["iron-chest"] = { name = "iron-chest", stack_size = 50, place_result = chest },
  ["electric-furnace"] = { name = "electric-furnace", stack_size = 50, place_result = furnace },
  inserter = { name = "inserter", stack_size = 50, place_result = inserter },
  ["underground-belt"] = { name = "underground-belt", stack_size = 50, place_result = underground },
}, entity = { ["steam-engine"] = engine, boiler = boiler, ["iron-chest"] = chest, ["electric-furnace"] = furnace,
  inserter = inserter }, recipe = {} }

local directions = require("scripts.directions")
local function same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end
check(same(directions.of(engine), { 0, 4 }) and same(directions.of(tank), { 0, 4 })
  and same(directions.of(boiler), { 0, 4, 8, 12 }) and same(directions.of(chest), { 0 })
  and same(directions.of(unturnable), { 0 }) and #directions.of(rail) == 8 and directions.of(rail)[2] == 2,
  "directions come from supports_direction, the rotation flags and the two-direction types")
check(directions.resolve(engine, 12) == 4 and directions.resolve(engine, 8) == 0 and directions.resolve(engine, 4) == 4
  and directions.resolve(chest, 4) == 0 and directions.resolve(inserter, 2) == nil and directions.resolve(inserter, 8) == 8,
  "a two-direction entity asked for south or west faces north or east; an unturnable one faces north")
local w = directions.warning(engine, 12)
check(w and w.requested == 12 and w.will_face == 4 and w.note:find("faces only 0, 4", 1, true)
  and directions.warning(engine, 4) == nil and directions.warning(inserter, 2).will_face == nil,
  "a warning names the requested direction and the one it will face, or none when unknown")

local spatial = require("scripts.spatial")
local described = spatial.describe_prototype({ names = { "steam-engine", "boiler", "iron-chest", "electric-furnace" } })
local e = described["steam-engine"]
check(same(e.directions, { 0, 4 }) and e.stack_size == 10 and #e.fluid_ports == 2
  and e.fluid_ports[1].position.y == -2 and e.fluid_ports[1].target.y == -3 and e.fluid_ports[1].filter == "steam"
  and e.fluid_ports[2].direction == 8 and e.fluid_ports[2].target.y == 3,
  "describe_prototype gives an entity's directions, its item's stack size and its fluid ports facing north")
local b = described.boiler
check(same(b.directions, { 0, 4, 8, 12 }) and b.slots.fuel == 1 and b.slots.burnt_result == nil
  and #b.fluid_ports == 3 and b.fluid_ports[3].flow == "output" and b.fluid_ports[3].fluidbox == 2
  and b.fluid_ports[1].target.x == -2.5,
  "a boiler: four directions, a fuel slot, its water ports and its steam output")
check(same(described["iron-chest"].directions, { 0 }) and described["iron-chest"].slots.chest == 32
  and described["electric-furnace"].slots.source == 1 and described["electric-furnace"].slots.result == 1
  and described["electric-furnace"].slots.modules == 2 and described["iron-chest"].fluid_ports == nil,
  "slots by role: a chest's, a furnace's source, result and modules")
local tunnel = spatial.describe_prototype({ names = { "underground-belt" } })["underground-belt"]
check(tunnel.max_underground_distance == 5 and tunnel.belt_speed == 0.03125
  and described["iron-chest"].max_underground_distance == nil,
  "an underground belt gives its entrance-to-exit reach")

local placed = spatial.can_place({ placements = {
  { item = "steam-engine", position = { x = 10.5, y = 10.5 }, direction = 12 },
  { item = "steam-engine", position = { x = 20.5, y = 10.5 }, direction = 4 },
  { item = "iron-chest", position = { x = 30.5, y = 10.5 }, direction = 4 },
} }).results
check(placed[1].can_place and placed[1].direction == 4 and placed[1].direction_warning.requested == 12
  and placed[1].direction_warning.will_face == 4 and asked[1] == 4,
  "can_place checks and returns the direction the game will build, with a warning")
check(placed[2].direction == 4 and placed[2].direction_warning == nil and placed[3].direction == 0
  and placed[3].direction_warning.will_face == 0,
  "a direction the entity has needs no warning; an unturnable one faces north")

os.exit(failures == 0 and 0 or 1)
