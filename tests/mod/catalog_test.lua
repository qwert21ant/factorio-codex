local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end

local technologies = {}
local body = { valid = true, position = { x = 0, y = 0 }, surface = {},
  force = { recipes = { ["iron-gear-wheel"] = { enabled = true } }, technologies = technologies } }
package.loaded["scripts.companion"] = {
  require_companion = function() return body end,
  get = function() return body end,
}
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
package.loaded["scripts.tasks"] = { active_summary = function() return nil end }
_G.defines = { build_check_type = { manual = 1, ghost_revive = 5 }, inventory = {} }

local placed = { { name = "small-electric-pole", count = 1 } }
local pole = { name = "small-electric-pole", type = "electric-pole", items_to_place_this = placed,
  tile_width = 1, tile_height = 1,
  get_supply_area_distance = function() return 2.5 end, get_max_wire_distance = function() return 7.5 end }
local assembler = { name = "assembling-machine-2", type = "assembling-machine",
  items_to_place_this = { { name = "assembling-machine-2", count = 1 } }, tile_width = 3, tile_height = 3,
  electric_energy_source_prototype = { drain = 1000 / 12 },
  get_crafting_speed = function() return 0.75 end, get_max_energy_usage = function() return 2500 end }
_G.prototypes = {
  item = {
    ["iron-gear-wheel"] = { name = "iron-gear-wheel", stack_size = 100 },
    ["iron-plate"] = { name = "iron-plate", stack_size = 100 },
    ["small-electric-pole"] = { name = "small-electric-pole", stack_size = 50, place_result = pole },
    ["assembling-machine-2"] = { name = "assembling-machine-2", stack_size = 50, place_result = assembler },
    ["item-unknown"] = { name = "item-unknown", stack_size = 1, hidden = true },
  },
  entity = {
    ["small-electric-pole"] = pole,
    ["assembling-machine-2"] = assembler,
    ["iron-ore"] = { name = "iron-ore", type = "resource" },
    ["small-electric-pole-remnants"] = { name = "small-electric-pole-remnants", type = "corpse" },
  },
  recipe = {
    ["iron-gear-wheel"] = { name = "iron-gear-wheel", ingredients = { { name = "iron-plate", amount = 2 } },
      products = { { name = "iron-gear-wheel", amount = 1 } }, energy = 0.5, category = "crafting" },
    ["iron-gear-wheel-recycling"] = { name = "iron-gear-wheel-recycling", hidden = true },
  },
  fluid = { water = { name = "water", default_temperature = 15, max_temperature = 100 } },
  technology = { automation = { name = "automation" } },
}
technologies.automation = { name = "automation", researched = true, prerequisites = {},

  prototype = { research_unit_energy = 600, research_unit_ingredients = { { name = "automation-science-pack", amount = 1 } },
    research_unit_count = 10, effects = { { type = "unlock-recipe", recipe = "assembling-machine-1" } } } }

local catalog = require("scripts.catalog")
local spatial = require("scripts.spatial")

local gear = catalog.search_prototypes({ query = "gear" })
check(#gear.matches == 1 and gear.matches[1].name == "iron-gear-wheel" and gear.total == 1
  and table.concat(gear.matches[1].types, ",") == "item,recipe",
  "search finds a name by a word in it and says which kinds have it, hidden recycling left out")
local pole_search = catalog.search_prototypes({ query = "Electric pole" })
check(#pole_search.matches == 1 and pole_search.matches[1].name == "small-electric-pole"
  and table.concat(pole_search.matches[1].types, ",") == "item,entity",
  "every word must match, case and spaces aside; a corpse entity is not listed")
local ore = catalog.search_prototypes({ query = "ore", kind = "entity" })
check(#ore.matches == 1 and ore.matches[1].name == "iron-ore", "kind narrows the search; a resource is listed")
local hidden = catalog.search_prototypes({ query = "unknown" })
check(#hidden.matches == 0 and hidden.total == 0 and hidden.partial == nil, "hidden prototypes are never matched")
local partial = catalog.search_prototypes({ query = "iron gearbox" })
check(partial.partial == true and partial.matches[1].name:match("^iron") ~= nil,
  "with no full match, names with the most long words come back marked partial")
local stem = catalog.search_prototypes({ query = "assembler 2" })
check(#stem.matches == 1 and stem.matches[1].name == "assembling-machine-2"
  and catalog.search_prototypes({ query = "gears" }).matches[1].name == "iron-gear-wheel"
  and catalog.search_prototypes({ query = "pole", kind = "recipe" }).total == 0, "a word finds a name by its stem or singular")
local limited = catalog.search_prototypes({ query = "iron", limit = 1 })
check(#limited.matches == 1 and limited.truncated == true and limited.total == 3, "limit truncates and says so")
local exact = catalog.search_prototypes({ query = "iron_plate" })
check(exact.matches[1].name == "iron-plate", "an exact name ranks first")
local titled = catalog.search_prototypes({ query = "lamp", include = { "iron-plate", "no-such-name" } })
check(#titled.matches == 1 and titled.matches[1].name == "iron-plate", "include adds names the game has, found by title")
check(not pcall(catalog.search_prototypes, { query = "--" }) and not pcall(catalog.search_prototypes, { query = "a", kind = "tile" })
  and not pcall(catalog.search_prototypes, { query = "a", limit = 51 }), "bad query, kind and limit are refused")

local described = spatial.describe_prototype({ names = { "gear", "iron-gear-wheel", "small-electric-pole",
  "assembling-machine-2", "water", "automation" } })
check(described.gear.kind == "unknown" and described.gear.did_you_mean[1] == "iron-gear-wheel",
  "an unknown name comes back with the closest names")
local wheel = described["iron-gear-wheel"]
check(wheel.kind == "item" and wheel.recipe.ingredients["iron-plate"] == 2 and wheel.recipe.energy == 0.5
  and wheel.recipe.enabled == true and wheel.recipe.kind == nil, "auto adds a same-named recipe to an item")
local small = described["small-electric-pole"]
check(small.supply_area_distance == 2.5 and small.max_wire_distance == 7.5 and small.max_power_kw == nil,
  "a pole gives its supply area and wire reach")
local am2 = described["assembling-machine-2"]
check(am2.max_power_kw == 150 and am2.drain_kw == 5 and am2.max_energy_usage == nil and am2.energy == "electric",
  "power is in kW with the idle drain beside it")
check(described.water.kind == "fluid" and described.water.default_temperature == 15, "a fluid is described")
local tech = described.automation
check(tech.kind == "technology" and tech.researched == true and tech.science_count == 10 and tech.unit_time_s == 10
  and tech.unlocks[1] == "assembling-machine-1" and tech.recipe == nil, "a technology is described as research status lists it")
check(spatial.describe_prototype({ names = { "water" }, kind = "fluid" })["fluid:water"].kind == "fluid"
  and spatial.describe_prototype({ names = { "water" }, kind = "item" })["item:water"].kind == "unknown",
  "explicit fluid kind works and a wrong kind stays unknown")

os.exit(failures == 0 and 0 or 1)
