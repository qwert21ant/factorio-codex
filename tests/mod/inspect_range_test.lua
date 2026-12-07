local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
local mock = dofile(here .. "/factorio_api_mock.lua")
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name)
  print((ok and "ok   " or "FAIL ") .. name)
  if not ok then failures = failures + 1 end
end

local body
package.loaded["scripts.companion"] = {
  require_companion = function()
    if not (body and body.valid) then error("companion 'Codex' does not exist — call connect_status first") end
    return body
  end,
}
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)

local entity = mock.entity({
  valid = true, name = "stone-furnace", type = "furnace", direction = 0,
  position = { x = 30, y = 0 }, electric_network_id = 17, energy = 2400,
  power_usage = 90, power_production = 0,
  burner = { remaining_burning_fuel = 1250, currently_burning = { name = { name = "coal", fuel_value = 4000 }, quality = { name = "normal" } } },
  prototype = { burner_prototype = { effectivity = 0.8 }, electric_energy_source_prototype = {
    buffer_capacity = 5000,
    get_input_flow_limit = function(quality) return quality and quality.name == "uncommon" and 156 or nil end,
    get_output_flow_limit = function(quality) return quality and quality.name == "uncommon" and 0 or nil end,
  } },
  quality = { name = "uncommon" },
})
local found_entity = entity
local inspection_queries = 0
local surface = {
  find_entities_filtered = function(filter)
    inspection_queries = inspection_queries + 1
    check(filter.position.x == found_entity.position.x and filter.position.y == found_entity.position.y,
      "inspection searches only the accepted target coordinate")
    return { found_entity }
  end,
}
entity.surface = surface
_G.defines = { inventory = { fuel = 1, chest = 1, crafter_input = 2, crafter_output = 3, crafter_trash = 4,
  crafter_modules = 5, assembling_machine_dump = 6, lab_input = 2, lab_trash = 3, cargo_wagon = 1, character_corpse = 1,
  car_trunk = 2 }, entity_status = {} }
_G.game = { connected_players = { { surface = surface, position = { x = 1000, y = 1000 } } } }

local inspect = require("scripts.inspect")

body = nil
local pre_spawn, pre_spawn_error = pcall(inspect.inspect, {})
check(not pre_spawn and tostring(pre_spawn_error):match("does not exist") ~= nil,
  "pre-spawn inspection requires the Codex body before validating targets")

body = mock.entity({ valid = false, position = { x = 0, y = 0 }, surface = surface })
local dead, dead_error = pcall(inspect.inspect, { targets = { { x = 0, y = 0 } } })
check(not dead and tostring(dead_error):match("does not exist") ~= nil,
  "dead-body inspection cannot fall back to a connected player")

body = mock.entity({ valid = true, position = { x = 0, y = 0 }, surface = surface })
entity.position = { x = 30, y = 0 }
local at_limit, at_limit_result = pcall(inspect.inspect, { targets = { entity.position } })
check(at_limit and type(at_limit_result.entities) == "table"
  and at_limit_result.evidence_class == "fresh_local_exact"
  and at_limit_result.scope == "within_30_tiles_of_codex_at_source_tick"
  and at_limit_result.entities[1].name == "stone-furnace"
  and at_limit_result.entities[1].electrical.network_id == 17
  and at_limit_result.entities[1].electrical.energy == 2400
  and at_limit_result.entities[1].electrical.buffer_capacity == 5000
  and at_limit_result.entities[1].electrical.input_flow_limit == 156
  and at_limit_result.entities[1].electrical.output_flow_limit == 0
  and at_limit_result.entities[1].burner.remaining_burning_fuel == 1250
  and at_limit_result.entities[1].burner.currently_burning == "coal"
  and at_limit_result.entities[1].burner.current_fuel_value == 4000
  and at_limit_result.entities[1].burner.effectivity == 0.8
  and at_limit_result.name == nil and at_limit_result.position == nil,
  "batched inspection accepts an exact target and reports electrical network, energy, and limits")

local current_fuel = entity.burner.currently_burning
local function checks_unreadable_fuel(label, current, expected_name, expected_value)
  entity.burner.currently_burning = current
  local ok, result = pcall(inspect.inspect, { targets = { entity.position } })
  local facts = ok and result.entities[1].burner
  check(facts and facts.remaining_burning_fuel == 1250 and facts.effectivity == 0.8
    and facts.currently_burning == expected_name and facts.current_fuel_value == expected_value, label)
  entity.burner.currently_burning = current_fuel
end
checks_unreadable_fuel("missing current fuel preserves other burner facts", nil)
checks_unreadable_fuel("unreadable current item prototype preserves other burner facts",
  setmetatable({}, { __index = function() error("unreadable item prototype") end }))
checks_unreadable_fuel("unreadable item name cannot leak a prototype into inspection",
  { name = setmetatable({}, { __index = function() error("unreadable item name") end }) })
checks_unreadable_fuel("unreadable fuel value preserves the readable item name",
  { name = setmetatable({ name = "coal" }, { __index = function() error("unreadable fuel value") end }) }, "coal")
entity.burner.currently_burning = nil
mock.unreadable(entity.burner, "currently_burning")
checks_unreadable_fuel("unreadable current fuel preserves other burner facts", nil)
mock.unreadable(entity.burner, "currently_burning", false)
entity.burner.currently_burning = current_fuel

entity.position = { x = 30.000001, y = 0 }
local beyond = inspect.inspect({ targets = { entity.position } })
check(beyond.entities[1].error:match("within 30 tiles") ~= nil,
  "batched inspection rejects a target beyond 30 tiles by epsilon")

local batch = inspect.inspect({ targets = { { x = 0, y = 30.000001 } } })
check(batch.entities[1].error:match("within 30 tiles") ~= nil,
  "batched public inspection reports an over-range target as a physical rejection")

entity.position = { x = 1, y = 0 }
entity.valid = false
local absent = inspect.inspect({ targets = { entity.position } })
check(absent.entities[1].error:match("call observe_local first") ~= nil
  and absent.entities[1].error:match("look_around") == nil,
  "missing-entity guidance names only the public observe_local tool")

-- A position nothing stands on names the nearest entity instead of reading
-- it; a footprint holds every tile of a bigger machine.
entity.valid = true
local accepted_find = surface.find_entities_filtered
surface.find_entities_filtered = function() return { found_entity } end
entity.position = { x = -120.5, y = -152.5 }
entity.bounding_box = { left_top = { x = -120.85, y = -152.85 }, right_bottom = { x = -120.15, y = -152.15 } }
body.position = { x = -118, y = -150 }
local beside = inspect.inspect({ targets = { { x = -120.5, y = -153.5 } } })
check(beside.entities[1].error ~= nil and beside.entities[1].name == nil
  and beside.entities[1].error:match("nothing stands at %(%-120.5, %-153.5%)") ~= nil
  and beside.entities[1].error:match("stone%-furnace at %(%-120.5, %-152.5%)") ~= nil,
  "an empty position beside an entity is reported empty, naming the neighbour")
local on_it = inspect.inspect({ targets = { { x = -120.5, y = -152.5 } } })
check(on_it.entities[1].name == "stone-furnace", "the position an entity stands on still reads it")
entity.position = { x = -119.5, y = -151.5 }
entity.bounding_box = { left_top = { x = -120.7, y = -152.7 }, right_bottom = { x = -118.3, y = -150.3 } }
local corner = inspect.inspect({ targets = { { x = -120.5, y = -152.5 } } })
check(corner.entities[1].name == "stone-furnace", "any tile of a bigger entity's footprint reads it")
entity.bounding_box, body.position, entity.position = nil, { x = 0, y = 0 }, { x = 1, y = 0 }
surface.find_entities_filtered = accepted_find
entity.valid = true

local pickup = mock.entity({ valid = true, name = "transport-belt", type = "transport-belt", position = { x = 0.5, y = -1.5 } })
local drop = mock.entity({ valid = true, name = "stone-furnace", type = "furnace", position = { x = 0.5, y = 1.5 } })
local inserter = mock.entity({
  valid = true, name = "burner-inserter", type = "inserter", direction = 0,
  position = { x = 0.5, y = 0.5 }, pickup_position = { x = 0.5, y = -0.7 },
  drop_position = { x = 0.5, y = 1.3 }, pickup_target = pickup, drop_target = drop,
  prototype = {},
})
found_entity = inserter
local inserter_result = inspect.inspect({ targets = { inserter.position } }).entities[1]
check(inserter_result.pickup_position.x == 0.5 and inserter_result.pickup_position.y == -0.7
  and inserter_result.drop_position.x == 0.5 and inserter_result.drop_position.y == 1.3
  and inserter_result.pickup_target.name == "transport-belt"
  and inserter_result.pickup_target.type == "transport-belt"
  and inserter_result.pickup_target.position.y == -1.5
  and inserter_result.drop_target.name == "stone-furnace"
  and inserter_result.drop_target.position.y == 1.5,
  "inserter inspection reports exact runtime endpoints and valid target identities")

inserter.pickup_target = mock.entity({ valid = false })
inserter.drop_target = nil
local no_targets = inspect.inspect({ targets = { inserter.position } }).entities[1]
check(no_targets.pickup_target == nil and no_targets.drop_target == nil,
  "inserter inspection omits invalid and absent targets")
check(no_targets.holding == nil, "no hand reading, no holding field")

-- What the inserter's hand holds now: item, count, quality; false when empty.
inserter.held_stack = mock.item_stack({ valid_for_read = true, name = "iron-plate", count = 3, quality = { name = "rare" } })
local holding = inspect.inspect({ targets = { inserter.position } }).entities[1].holding
check(holding and holding.item == "iron-plate" and holding.count == 3 and holding.quality == "rare",
  "an inserter reports the stack in its hand")
inserter.held_stack = mock.item_stack({ valid_for_read = false })
check(inspect.inspect({ targets = { inserter.position } }).entities[1].holding == false,
  "an empty hand is holding false")

local connected_pipe = mock.entity({ valid = true, name = "pipe", type = "pipe", position = { x = 2, y = 1 } })
local fluidbox = { [1] = {} }
fluidbox.get_pipe_connections = function(index)
  check(index == 1, "fluid endpoint inspection requests the exact fluidbox index")
  return { { position = { x = 1, y = 0.5 }, target_position = { x = 1.5, y = 0.5 }, connection_type = "normal",
    flow_direction = "input-output", target = mock.fluidbox({ owner = connected_pipe }) } }
end
fluidbox.get_prototype = function(index)
  return { index = index, production_type = "output", filter = { name = "water" } }
end
local pump = mock.entity({ valid = true, name = "offshore-pump", type = "offshore-pump", direction = 4,
  position = { x = 1, y = 1 }, prototype = {}, fluidbox = fluidbox })
found_entity = pump
local pump_result = inspect.inspect({ targets = { pump.position } }).entities[1]
check(pump_result.fluid_connections[1]
  and pump_result.fluid_connections[1].position.x == 1
  and pump_result.fluid_connections[1].position.y == 0.5
  and pump_result.fluid_connections[1].target_position.x == 1.5
  and pump_result.fluid_connections[1].target_position.y == 0.5
  and pump_result.fluid_connections[1].production_type == "output"
  and pump_result.fluid_connections[1].filter == "water"
  and pump_result.fluid_connections[1].connected_target.name == "pipe",
  "entity inspection exposes live fluid endpoints and their connected target")
local native_prototype = fluidbox.get_prototype
for _, unreadable in ipairs({
  function(index) return { native_prototype(index), native_prototype(index) } end,
  function() error("unreadable native prototype") end,
}) do
  fluidbox.get_prototype = unreadable
  local endpoint = inspect.inspect({ targets = { pump.position } }).entities[1].fluid_connections[1]
  check(endpoint and endpoint.position.x == 1 and endpoint.filter == nil and endpoint.production_type == nil,
    "unproven native prototype preserves observed endpoint geometry without inventing filter or direction")
end
fluidbox.get_prototype = native_prototype

-- Per port: what the box takes (its recipe filter, else its locked fluid)
-- and the fluid the connection meets (what the box it reaches holds, else
-- that box's segment). A refinery with heavy oil piped to its crude inlet.
local heavy_pipe = mock.entity({ valid = true, name = "pipe", type = "pipe", position = { x = 4.5, y = 6.5 },
  fluidbox = setmetatable({ [1] = { name = "heavy-oil", amount = 100 } }, { __len = function() return 1 end }) })
local crude_pipe = mock.entity({ valid = true, name = "pipe", type = "pipe", position = { x = 2.5, y = 6.5 },
  fluidbox = { get_fluid_segment_contents = function() return { ["crude-oil"] = 40 } end } })
local refinery_boxes = setmetatable({
  get_filter = function(index) return index == 2 and { name = "crude-oil" } or nil end,
  get_locked_fluid = function(index) return index == 1 and "crude-oil" or nil end,
  get_prototype = function(index) return { index = index, production_type = "input" } end,
  get_pipe_connections = function(index)
    local pipe = index == 2 and heavy_pipe or crude_pipe
    return { { position = { x = pipe.position.x, y = 5.5 }, target_position = pipe.position, connection_type = "normal",
      flow_direction = "input", target = mock.fluidbox({ owner = pipe }), target_fluidbox_index = 1 } }
  end,
}, { __len = function() return 2 end })
local refinery = mock.entity({ valid = true, name = "oil-refinery", type = "assembling-machine", direction = 0,
  position = { x = 3.5, y = 3.5 }, prototype = {}, fluidbox = refinery_boxes })
found_entity = refinery
local refinery_ports = inspect.inspect({ targets = { refinery.position } }).entities[1].fluid_connections
local swapped, fed
for _, row in ipairs(refinery_ports or {}) do
  if row.fluidbox_index == 2 then swapped = row else fed = row end
end
check(swapped and swapped.takes == "crude-oil" and swapped.meets == "heavy-oil" and swapped.mismatch == true
  and swapped._target_entity == nil and swapped.connected_target.name == "pipe",
  "a crude-oil inlet meeting a pipe of heavy oil reports takes, meets and mismatch")
check(fed and fed.takes == "crude-oil" and fed.meets == "crude-oil" and fed.mismatch == nil,
  "a box with no filter takes its locked fluid; an empty box met reads its segment's fluid; matching is no mismatch")

local ore = mock.entity({ valid = true, name = "iron-ore", type = "resource", position = { x = 2.25, y = 0.25 }, amount = 873 })
local drill = mock.entity({
  valid = true, name = "burner-mining-drill", type = "mining-drill", direction = 4,
  position = { x = 2, y = 0 }, mining_target = ore,
  drop_position = { x = 3.3, y = -0.5 }, drop_target = drop, prototype = {},
})
found_entity = drill
local drill_result = inspect.inspect({ targets = { drill.position } }).entities[1]
check(drill_result.mining_target.name == "iron-ore"
  and drill_result.mining_target.type == "resource"
  and drill_result.mining_target.position.x == 2.25
  and drill_result.mining_target.amount == 873
  and drill_result.drop_position.x == 3.3 and drill_result.drop_position.y == -0.5
  and drill_result.drop_target.name == "stone-furnace"
  and drill_result.drop_target_bound == true,
  "mining drill inspection reports its runtime output endpoint, recipient, and valid current resource target")

drill.drop_target = nil
local unbound_drill = inspect.inspect({ targets = { drill.position } }).entities[1]
check(unbound_drill.drop_position.x == 3.3 and unbound_drill.drop_target == false
  and unbound_drill.drop_target_bound == false,
  "mining drill inspection preserves the endpoint and explicit unbound recipient sentinel")

drill.drop_target = mock.entity({ valid = false })
local invalid_recipient_drill = inspect.inspect({ targets = { drill.position } }).entities[1]
check(invalid_recipient_drill.drop_target == false
  and invalid_recipient_drill.drop_target_bound == false
  and type(invalid_recipient_drill.drop_target) ~= "table",
  "an invalid drill recipient is explicitly unbound and never encoded as an empty object")

drill.mining_target = mock.entity({ valid = false })
local no_mining_target = inspect.inspect({ targets = { drill.position } }).entities[1]
check(no_mining_target.mining_target == nil, "mining drill inspection omits an invalid resource target")

local belt = mock.entity({
  valid = true, name = "transport-belt", type = "transport-belt", direction = 4,
  position = { x = 3.5, y = 0.5 }, prototype = {},
  get_max_transport_line_index = function() return 2 end,
  get_transport_line = function(index)
    return { get_contents = function()
      if index == 1 then return { { name = "iron-ore", count = 3, quality = "normal" } } end
      return { { name = "iron-ore", count = 2, quality = "normal" }, { name = "coal", count = 1, quality = "normal" } }
    end }
  end,
})
found_entity = belt
local belt_result = inspect.inspect({ targets = { belt.position } }).entities[1]
check(belt_result.lanes.left["iron-ore"] == 3 and belt_result.lanes.right["iron-ore"] == 2
  and belt_result.lanes.right.coal == 1 and belt_result.lane_mix == "mixed",
  "belt inspection reports each lane's contents and their mix")

-- Inventories by role: typed getters, and the type's own define only where
-- no getter exists (never an alias probe).
local function stock(contents)
  return { is_empty = function() return #contents == 0 end, get_contents = function() return contents end }
end
found_entity = entity
entity.type = "furnace"
entity.burner = { remaining_burning_fuel = 0 }
local getters = {}
entity.get_fuel_inventory = function() getters[#getters + 1] = "fuel"; return stock({ { name = "coal", count = 1 } }) end
entity.get_output_inventory = function() getters[#getters + 1] = "output"; return stock({}) end
entity.get_burnt_result_inventory = function() getters[#getters + 1] = "burnt_result"; return nil end
entity.get_module_inventory = function() getters[#getters + 1] = "modules"; return stock({ { name = "speed-module", count = 2 } }) end
local probed = {}
entity.get_inventory = function(index)
  probed[#probed + 1] = index
  if index == defines.inventory.crafter_input then return stock({}) end
  if index == defines.inventory.crafter_trash then return stock({ { name = "iron-ore", count = 3 } }) end
  return nil
end
local furnace_buffers = inspect.inspect({ targets = { entity.position } }).entities[1].inventories
check(furnace_buffers.fuel.coal == 1 and next(furnace_buffers.input) == nil and next(furnace_buffers.output) == nil
  and furnace_buffers.modules["speed-module"] == 2 and furnace_buffers.trash["iron-ore"] == 3
  and furnace_buffers.burnt_result == nil and furnace_buffers.main == nil,
  "furnace inspection shows fuel, input and output even when empty, and modules and trash when they hold items")
check(#probed == 2 and probed[1] == defines.inventory.crafter_input and probed[2] == defines.inventory.crafter_trash
  and table.concat(getters, ",") == "output,fuel,burnt_result,modules",
  "inventories are read through the typed getters and the furnace's crafter defines only")

entity.burner = nil
entity.get_fuel_inventory = function() return nil end
entity.get_module_inventory = function() return nil end
entity.get_inventory = function(index)
  if index == defines.inventory.crafter_input then return stock({}) end
  return nil
end
local electric_buffers = inspect.inspect({ targets = { entity.position } }).entities[1].inventories
check(electric_buffers.fuel == nil and next(electric_buffers.input) == nil and next(electric_buffers.output) == nil
  and electric_buffers.modules == nil and electric_buffers.trash == nil,
  "furnace inspection exposes only inventory compartments that actually exist")

-- A cargo wagon's cargo, a car's trunk and a corpse's contents are its main
-- inventory, through the define of its own type.
local function main_of(kind, define, contents)
  entity.type = kind
  entity.get_fuel_inventory = function() return nil end
  entity.get_burnt_result_inventory = function() return nil end
  entity.get_module_inventory = function() return nil end
  entity.get_output_inventory = function() error("a vehicle's or corpse's contents are not read as output") end
  entity.get_inventory = function(index)
    if index == defines.inventory[define] then return stock(contents) end
    return nil
  end
  return inspect.inspect({ targets = { entity.position } }).entities[1].inventories
end
local wagon = main_of("cargo-wagon", "cargo_wagon", { { name = "iron-plate", count = 400 } })
check(wagon and wagon.main["iron-plate"] == 400 and wagon.output == nil, "a cargo wagon's cargo shows as main")
local corpse = main_of("character-corpse", "character_corpse", { { name = "coal", count = 7 } })
check(corpse and corpse.main.coal == 7, "a character corpse's contents show as main")
local trunk = main_of("car", "car_trunk", { { name = "wood", count = 3 } })
check(trunk and trunk.main.wood == 3, "a car's trunk shows as main")
entity.type = "furnace"
entity.get_output_inventory = function() return stock({}) end

local queries_before_single = inspection_queries
local single, single_error = pcall(inspect.inspect, { position = { x = 0, y = 0 } })
check(not single and tostring(single_error):match("targets must be a non%-empty array") ~= nil
  and inspection_queries == queries_before_single,
  "removed single-target inspection shape is rejected before a surface query")

local empty, empty_error = pcall(inspect.inspect, { targets = {} })
check(not empty and tostring(empty_error):match("targets must be a non%-empty array") ~= nil,
  "inspection rejects an empty targets array")

-- Up to 64 positions are read; the rest are reported as omitted.
local too_many = {}
for i = 1, 70 do too_many[i] = { x = entity.position.x, y = entity.position.y } end
local queries_before_many = inspection_queries
local oversized = inspect.inspect({ targets = too_many })
check(#oversized.entities == 64 and oversized.omitted == 6 and inspection_queries - queries_before_many == 64
  and oversized.entities[64].name == "stone-furnace",
  "inspection reads the first 64 targets and reports the other 6 as omitted")
-- As a job, 64 positions spread over ticks: about 15 a tick at 600 work items.
local state = inspect.job.start({ targets = too_many })
local per_tick, result = {}, nil
repeat
  local before = inspection_queries
  result = inspect.job.step(state, { left = 600 })
  per_tick[#per_tick + 1] = inspection_queries - before
until result or #per_tick > 10
local most = 0
for _, n in ipairs(per_tick) do most = math.max(most, n) end
check(result and #result.entities == 64 and result.omitted == 6 and #per_tick >= 4 and most <= 15,
  "an inspect job reads 64 positions over " .. #per_tick .. " ticks, at most " .. most .. " a tick")
local exact = inspect.inspect({ targets = { too_many[1] } })
check(exact.omitted == nil, "a call within the limit omits nothing")

-- A cargo landing pad shows its stock and its requests (its window).
defines.inventory.cargo_landing_pad_main = 1
defines.logistic_section_type = { manual = 0 }
local pad_main = mock.inventory({})
pad_main.get_contents = function()
  return { { name = "space-science-pack", quality = "normal", count = 40 }, { name = "calcite", quality = "normal", count = 5 } }
end
pad_main.get_item_count = function(item) return (type(item) == "table" and item.name or item) == "space-science-pack" and 40 or 0 end
local pad_section = mock.logistic_section({ index = 1, type = 0, is_manual = true, active = true, group = "", filters_count = 1 })
pad_section.get_slot = function() return { value = { type = "item", name = "space-science-pack", quality = "normal" }, min = 100 } end
local pad = mock.entity({ valid = true, name = "cargo-landing-pad", type = "cargo-landing-pad", direction = 0,
  position = { x = 2.5, y = 2.5 }, surface = surface })
pad.get_inventory = function(id) assert(id == defines.inventory.cargo_landing_pad_main); return pad_main end
pad.get_logistic_sections = function()
  local sections = mock.logistic_sections({})
  mock.read(sections, "sections", function() return { pad_section } end)
  return sections
end
found_entity = pad
local pad_read = inspect.inspect({ targets = { { x = 2.5, y = 2.5 } } }).entities[1]
local landing = pad_read.landing_pad
check(landing and #landing.inventory == 2 and landing.inventory[1].item == "calcite"
  and landing.inventory[2].item == "space-science-pack" and landing.inventory[2].count == 40
  and landing.requests[1].items[1].item == "space-science-pack" and landing.requests[1].items[1].min == 100
  and landing.requests[1].items[1].have == 40 and pad_read.silo == nil,
  "a landing pad's inspection shows its stock and its requests with what it has")

-- Underground diagnosis must describe the native pair, without inferring a
-- pairing from nearby geometry or exposing a neighbour in an uncharted chunk.
local pair_charted = true
body.force = body.force or {}
body.force.is_chunk_charted = function() return pair_charted end
local other_end = mock.entity({ valid = true, name = "underground-belt", type = "underground-belt",
  position = { x = 34.5, y = 0.5 }, force = body.force })
local underground = mock.entity({ valid = true, name = "underground-belt", type = "underground-belt",
  position = { x = 29.5, y = 0.5 }, force = body.force, direction = 4, belt_to_ground_type = "input", neighbours = other_end })
found_entity = underground
local paired = inspect.inspect({ targets = { underground.position } }).entities[1]
check(paired.belt_to_ground_type == "input" and paired.underground_neighbour.name == "underground-belt"
  and paired.underground_neighbour.position.x == 34.5, "underground inspection reports native input/output and its actual paired endpoint")
underground.belt_to_ground_type, underground.neighbours = "output", nil
local unpaired = inspect.inspect({ targets = { underground.position } }).entities[1]
check(unpaired.belt_to_ground_type == "output" and unpaired.underground_neighbour == false,
  "an unpaired underground end is explicit, without guessing a nearby partner")
underground.neighbours = other_end
pair_charted = false
local hidden_pair = inspect.inspect({ targets = { underground.position } }).entities[1]
check(hidden_pair.underground_neighbour == nil, "an underground neighbour in an uncharted chunk is omitted")
pair_charted = true
other_end.force = {}
check(inspect.inspect({ targets = { underground.position } }).entities[1].underground_neighbour == nil,
  "an underground neighbour belonging to another force is omitted")
mock.unreadable(underground, "neighbours")
local unreadable_pair = inspect.inspect({ targets = { underground.position } }).entities[1]
check(unreadable_pair.belt_to_ground_type == "output" and unreadable_pair.underground_neighbour == nil,
  "an unreadable pairing does not invent an unpaired result or erase the readable end type")

-- A splitter read at its position gives its priorities and filter, the
-- defaults included.
local splitter = mock.entity({ valid = true, name = "splitter", type = "splitter", position = { x = 29.5, y = 1 },
  force = body.force, direction = 4, splitter_input_priority = "left", splitter_output_priority = "none" })
found_entity = splitter
local split = inspect.inspect({ targets = { splitter.position } }).entities[1]
check(split.splitter and split.splitter.input_priority == "left" and split.splitter.output_priority == "none"
  and split.splitter.filter == false, "a splitter's priorities and filter are read, defaults included")
splitter.splitter_output_priority, splitter.splitter_filter = "right", { name = "iron-plate" }
split = inspect.inspect({ targets = { splitter.position } }).entities[1]
check(split.splitter.output_priority == "right" and split.splitter.filter == "iron-plate", "a splitter's filter is named")

-- Exact construction and repair readiness does not claim dispatch/completion.
local native_calls = 0
local network = { all_construction_robots = 3, available_construction_robots = 0,
  get_item_count = function(id)
    native_calls = native_calls + 1
    check(id.name == "repair-pack" and id.quality == "normal", "repair stock query names its exact quality")
    return 2
  end,
  can_satisfy_request = function(id, count, buffers)
    native_calls = native_calls + 1
    check(count == 1 and buffers == true, "readiness asks native supply without moving items")
    return true
  end }
surface.find_logistic_networks_by_construction_area = function(position, force)
  check(position.x == found_entity.position.x and force == body.force, "readiness queries only the inspected own target")
  return { network }
end
local damaged = mock.entity({ valid = true, name = "stone-furnace", type = "furnace", force = body.force,
  position = { x = 1.5, y = 1.5 }, health = 150, max_health = 200,
  to_be_deconstructed = function() return false end, to_be_upgraded = function() return true end })
found_entity = damaged
local repair = inspect.inspect({ targets = { damaged.position } }).entities[1]
check(repair.repair.damaged and repair.repair.health == 150 and repair.repair.max_health == 200
  and repair.repair.readiness.coverage == "covered" and repair.repair.readiness.available_construction_robots == 0
  and repair.repair.readiness.material.can_supply and repair.construction.state == "entity_present"
  and repair.construction.upgrade_ordered and native_calls == 2,
  "damaged entity exposes health, busy native robots, pack supply and an uncompleted upgrade order")
damaged.health = 200
check(not inspect.inspect({ targets = { damaged.position } }).entities[1].repair.damaged and native_calls == 2,
  "healthy entity avoids unnecessary repair network queries")
local proxy = { valid = true, item_requests = { { name = "speed-module", quality = "uncommon", count = 2 } } }
network.get_item_count = function(id)
  check(id.name == "speed-module" and id.quality == "uncommon", "pending module readiness keeps the requested native quality")
  return 2
end
network.can_satisfy_request = function(id, count, buffers)
  check(id.name == "speed-module" and id.quality == "uncommon" and count == 2 and buffers == true,
    "pending module readiness checks native supply for that request")
  return true
end
damaged.item_request_proxy = proxy
local pending = inspect.inspect({ targets = { damaged.position } }).entities[1].construction
check(pending.state == "item_requests_pending" and pending.request_items["speed-module:uncommon"] == 2,
  "a built entity with an outstanding native module proxy is not described as fully supplied")
local ghost = mock.entity({ valid = true, name = "entity-ghost", type = "entity-ghost", force = body.force,
  position = { x = 2.5, y = 2.5 }, ghost_prototype = { items_to_place_this = { { name = "stone-furnace", count = 1 } } },
  quality = { name = "normal" }, item_requests = {} })
found_entity = ghost
surface.find_logistic_networks_by_construction_area = function() return {} end
local ghost_read = inspect.inspect({ targets = { ghost.position } }).entities[1].construction
check(ghost_read.state == "ghost_pending" and ghost_read.readiness.coverage == "uncovered"
  and ghost_read.readiness.material.can_supply == false,
  "uncovered ghost remains pending even though submission succeeded")
surface.find_logistic_networks_by_construction_area = function() error("native read unavailable") end
check(inspect.inspect({ targets = { ghost.position } }).entities[1].construction.readiness.coverage == "unknown",
  "failed coverage query reports uncertainty rather than no robots")
local count_queries = 0
surface.find_logistic_networks_by_construction_area = function()
  local list = {}
  for i = 1, 7 do list[i] = { all_construction_robots = 1, available_construction_robots = 1,
    get_item_count = function() count_queries = count_queries + 1; return 1 end,
    can_satisfy_request = function() return false end } end
  return list
end
local capped = inspect.inspect({ targets = { ghost.position } }).entities[1].construction.readiness
check(capped.omitted_networks == 3 and not capped.counts_complete and not capped.material.counts_complete
  and capped.construction_robots == 4 and count_queries == 4,
  "readiness caps work at four networks and marks truncated counts incomplete")

-- A ready rocket, its shadow and its cargo pod stand at their silo's centre:
-- a read there is the silo's (its silo block reports the rocket), locally
-- and remotely.
do
  local native_find = surface.find_entities_filtered
  local silo = mock.entity({ valid = true, name = "rocket-silo", type = "rocket-silo", force = body.force,
    position = { x = 5.5, y = 5.5 } })
  local at_centre = {}
  for _, kind in ipairs({ "rocket-silo-rocket", "rocket-silo-rocket-shadow", "cargo-pod" }) do
    at_centre[#at_centre + 1] = mock.entity({ valid = true, name = kind, type = kind, force = body.force,
      position = { x = 5.5, y = 5.5 } })
  end
  at_centre[#at_centre + 1] = silo
  surface.find_entities_filtered = function() return at_centre end
  body.force.is_chunk_charted = function() return true end
  local here = inspect.inspect({ targets = { { x = 5.5, y = 5.5 } } }).entities[1]
  body.position = { x = 500, y = 500 }
  local far = inspect.inspect({ targets = { { x = 5.5, y = 5.5 } } }).entities[1]
  body.position = { x = 0, y = 0 }
  surface.find_entities_filtered = native_find
  check(here.name == "rocket-silo" and here.remote == nil and far.name == "rocket-silo" and far.remote == true,
    "a silo's centre reads the silo, not its rocket or cargo pod, near and remote")
end

-- inspect {area}: own entities in one charted area of at most 64 x 64 as
-- compact rows, characters never listed, capped with an omitted count.
do
  local native_find = surface.find_entities_filtered
  local queries = {}
  local in_area = {
    mock.entity({ valid = true, name = "assembling-machine-1", type = "assembling-machine", direction = 4,
      position = { x = 10.5, y = 10.5 }, get_recipe = function() return { name = "iron-gear-wheel" } end }),
    mock.entity({ valid = true, name = "pipe", type = "pipe", direction = 0, position = { x = 12.5, y = 10.5 },
      fluidbox = { [1] = { name = "water", amount = 100 } } }),
    mock.entity({ valid = true, name = "character", type = "character", direction = 0, position = { x = 11, y = 11 } }),
    mock.entity({ valid = true, name = "entity-ghost", type = "entity-ghost", direction = 8, position = { x = 14.5, y = 12.5 },
      ghost_name = "transport-belt" }),
    mock.entity({ valid = true, name = "underground-belt", type = "underground-belt", direction = 4,
      position = { x = 16.5, y = 12.5 }, belt_to_ground_type = "output" }),
    mock.entity({ valid = true, name = "splitter", type = "splitter", direction = 4, position = { x = 18.5, y = 13 },
      splitter_input_priority = "none", splitter_output_priority = "left", splitter_filter = { name = "coal" } }),
    -- reaches in from a chunk that is not charted
    mock.entity({ valid = true, name = "storage-tank", type = "storage-tank", direction = 0, position = { x = -1.5, y = 10.5 } }),
  }
  local function matches(e, filter) return filter.type == nil or e.type == filter.type end
  surface.count_entities_filtered = function(filter)
    queries[#queries + 1] = filter
    local n = 0
    for _, e in ipairs(in_area) do if matches(e, filter) then n = n + 1 end end
    return n
  end
  surface.find_entities_filtered = function(filter)
    queries[#queries + 1] = filter
    local list = {}
    for _, e in ipairs(in_area) do if #list < filter.limit then list[#list + 1] = e end end
    return list
  end
  body.force.is_chunk_charted = function(_, chunk) return chunk.x >= 0 and chunk.y >= 0 end
  local area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 64, y = 64 } }
  local read = inspect.inspect({ area = area })
  local rows = read.entities
  check(#rows == 5 and rows[5].output_priority == "left" and rows[5].filter == "coal" and rows[5].input_priority == nil
    and rows[4].belt_to_ground_type == "output" and rows[1].name == "assembling-machine-1" and rows[1].recipe == "iron-gear-wheel"
    and rows[1].direction == 4 and rows[1].position.x == 10.5
    and rows[2].name == "pipe" and rows[2].fluid == "water" and rows[3].ghost_name == "transport-belt"
    and read.omitted == nil and read.area.right_bottom.x == 64
    and read.evidence_class == "fresh_exact_local_and_charted_remote",
    "an area read lists own entities as compact rows (an underground belt with its end, a splitter with what is set), never a character or an entity whose chunk is uncharted")
  local own_force = #queries == 3
  for _, filter in ipairs(queries) do
    own_force = own_force and filter.force == body.force and filter.area.left_top.x == 0 and filter.area.right_bottom.y == 64
  end
  check(own_force, "an area read is three engine queries of exactly that area on the body's force")

  local cap = inspect.AREA_ROWS
  inspect.AREA_ROWS = 1
  local capped = inspect.inspect({ area = area })
  inspect.AREA_ROWS = cap
  check(#capped.entities == 1 and capped.omitted == 5, "an area read past its row cap counts the rest as omitted")

  queries = {}
  local function refused(params, pattern, label)
    local ok, err = pcall(inspect.inspect, params)
    check(not ok and tostring(err):match(pattern) ~= nil and #queries == 0, label)
  end
  refused({ area = { left_top = { x = -40, y = 0 }, right_bottom = { x = 10, y = 10 } } }, "uncharted",
    "an area reaching uncharted land is refused before any query")
  refused({ area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 65, y = 10 } } }, "at most 64 x 64",
    "an area wider than 64 tiles is refused")
  refused({ area = area, targets = { { x = 1, y = 1 } } }, "not both", "targets and area together are refused")

  -- Many rows spread over ticks.
  in_area = {}
  for i = 1, 200 do
    in_area[i] = mock.entity({ valid = true, name = "transport-belt", type = "transport-belt", direction = 0,
      position = { x = (i % 60) + 0.5, y = math.floor(i / 60) + 0.5 } })
  end
  local state, done, ticks = inspect.job.start({ area = area }), nil, 0
  repeat ticks = ticks + 1; done = inspect.job.step(state, { left = 100 }) until done or ticks > 20
  check(done and #done.entities == 200 and ticks >= 4, "a 200-row area read spreads over " .. ticks .. " ticks")

  surface.find_entities_filtered = native_find
  surface.count_entities_filtered = nil
end

mock.assert_clean()
os.exit(failures == 0 and 0 or 1)
