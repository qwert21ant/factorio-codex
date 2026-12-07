-- Offline tests for get_items / auto-supply (scripts/actions/supply.lua) and
-- footprint clearing (build.clear_footprint): where items come from, in what
-- order, and how a shortfall is named. Nested physical actions are stubs that
-- move items in a small simulated world.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
local mock = dofile(here .. "/factorio_api_mock.lua")
local stacks = dofile(here .. "/item_stack_mock.lua")
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end

_G.storage = {}
_G.game = { tick = 100, create_inventory = stacks.create_inventory }
_G.defines = { inventory = { chest = 1, furnace_source = 2, furnace_result = 3 } }
_G.prototypes = { item = {
  ["iron-plate"] = { stack_size = 100 }, ["iron-gear-wheel"] = { stack_size = 100 },
  ["iron-ore"] = { stack_size = 50 }, coal = { stack_size = 50 }, wood = { stack_size = 100 },
  stone = { stack_size = 50 }, ["uranium-ore"] = { stack_size = 50 },
  ["transport-belt"] = { stack_size = 100, place_result = { name = "transport-belt" } },
  ["stone-furnace"] = { stack_size = 50, place_result = { name = "stone-furnace",
    collision_box = { left_top = { x = -0.9, y = -0.9 }, right_bottom = { x = 0.9, y = 0.9 } } } },
} }

-- The engine's recipe filter: which recipes make an item (supply caches it),
-- as a LuaCustomTable, which is userdata like the engine's. Quality's hidden
-- recycling recipe also makes iron-plate and sorts before the smelting one.
prototypes.get_recipe_filtered = function(filters)
  local wanted = filters[1].elem_filters[1].name
  return mock.custom_table(wanted == "iron-plate"
    and { ["iron-chest-recycling"] = {}, ["iron-plate"] = {} } or {})
end

local inventory = {}
local world = {}
local own_force, neutral = { name = "player" }, { name = "neutral" }
local recipes = {
  ["iron-gear-wheel"] = { name = "iron-gear-wheel", enabled = true, category = "crafting",
    ingredients = { { type = "item", name = "iron-plate", amount = 2 } },
    products = { { type = "item", name = "iron-gear-wheel", amount = 1 } } },
  ["iron-plate"] = { name = "iron-plate", enabled = true, category = "smelting",
    ingredients = { { type = "item", name = "iron-ore", amount = 1 } },
    products = { { type = "item", name = "iron-plate", amount = 1 } } },
  ["iron-chest-recycling"] = { name = "iron-chest-recycling", enabled = true, hidden = true,
    category = "recycling", ingredients = { { type = "item", name = "iron-chest", amount = 1 } },
    products = { { type = "item", name = "iron-plate", amount = 2 } } },
}
local body
body = {
  valid = true, position = { x = 0, y = 0 }, force = own_force,
  prototype = { crafting_categories = { crafting = true } },
  get_item_count = function(name) return inventory[type(name) == "table" and name.name or name] or 0 end,
  -- Inserts hand over real stacks (item_stack_mock), one per name over `inventory`.
  get_main_inventory = function() return stacks.view(inventory, function() return 1000 end) end,
}
own_force.recipes = recipes
own_force.is_chunk_charted = function(_, chunk) return chunk.x < 4 end

local function holder(items)
  return { get_item_count = function(name) return items[type(name) == "table" and name.name or name] or 0 end }
end
local function add(entity)
  entity.valid = true
  entity.force = entity.force or own_force
  entity.bounding_box = entity.bounding_box or { left_top = { x = entity.position.x - 0.5, y = entity.position.y - 0.5 },
    right_bottom = { x = entity.position.x + 0.5, y = entity.position.y + 0.5 } }
  world[#world + 1] = entity
  return entity
end
local function chest(position, items)
  local e = add({ type = "container", name = "wooden-chest", position = position, items = items })
  e.get_inventory = function() return holder(e.items) end
  return e
end
local function belt(position, items)
  local e = add({ type = "transport-belt", name = "transport-belt", position = position, items = items })
  e.get_transport_line = function(lane) return lane == 1 and holder(e.items) or holder({}) end
  return e
end
-- Natural entity prototypes, read through prototypes.get_entity_filtered.
local natural_protos = {
  ["iron-ore"] = { type = "resource", mineable_properties = { minable = true, products = { { name = "iron-ore", amount = 1 } } } },
  ["uranium-ore"] = { type = "resource", mineable_properties = { minable = true, required_fluid = "sulfuric-acid",
    products = { { name = "uranium-ore", amount = 1 } } } },
  ["huge-rock"] = { type = "simple-entity", mineable_properties = { minable = true,
    products = { { name = "stone", amount = 24 }, { name = "coal", amount = 24 } } } },
}
for _, name in ipairs({ "tree-01", "tree-02", "tree-03", "tree-04" }) do
  natural_protos[name] = { type = "tree", mineable_properties = { minable = true, products = { { name = "wood", amount = 4 } } } }
end
prototypes.get_entity_filtered = function(filters)
  local out = {}
  for name, proto in pairs(natural_protos) do
    for _, kind in ipairs(filters[1].type) do if proto.type == kind then out[name] = proto end end
  end
  return mock.custom_table(out)
end
local function natural(kind, name, position, products)
  return add({ type = kind, name = name, position = position, force = neutral,
    prototype = { mineable_properties = { minable = true, products = products } } })
end

local function matches_type(filter, kind)
  if filter == nil then return true end
  if type(filter) == "string" then return filter == kind end
  for _, value in ipairs(filter) do if value == kind then return true end end
  return false
end
local queries = {}
body.surface = { find_entities_filtered = function(args)
  queries[#queries + 1] = args
  assert(not (args.area and not args.radius and args.force), "no area scan on a force query")
  local out = {}
  for _, e in ipairs(world) do
    local ok = e.valid and matches_type(args.type, e.type) and (args.name == nil or matches_type(args.name, e.name))
      and (args.force == nil or args.force == e.force)
    if ok and args.position and args.radius then
      local dx, dy = e.position.x - args.position.x, e.position.y - args.position.y
      ok = dx * dx + dy * dy <= args.radius * args.radius
    elseif ok and args.position then
      -- A point query: the entities whose box contains the point.
      local box, p = e.bounding_box, args.position
      ok = p.x >= box.left_top.x and p.x <= box.right_bottom.x and p.y >= box.left_top.y and p.y <= box.right_bottom.y
    end
    if ok and args.area then
      local a, p = args.area, e.position
      ok = p.x >= a.left_top.x - 0.5 and p.x <= a.right_bottom.x + 0.5 and p.y >= a.left_top.y - 0.5 and p.y <= a.right_bottom.y + 0.5
    end
    if ok then out[#out + 1] = e end
    if args.limit and #out >= args.limit then break end
  end
  return out
end }

package.loaded["scripts.companion"] = { get = function() return body end, require_companion = function() return body end }
-- The registry (registry_test) lists own chests, landing pads and machine
-- outputs in charted chunks, and own drills; belts are never listed.
local HOLDER_TYPES = { container = true, ["cargo-landing-pad"] = true, furnace = true, ["assembling-machine"] = true }
local STORES = { container = true, ["cargo-landing-pad"] = true }
local function own_entries(keep)
  local rows = {}
  for _, e in ipairs(world) do
    if e.valid and e.force == own_force and keep(e)
      and own_force.is_chunk_charted(nil, { x = math.floor(e.position.x / 32), y = math.floor(e.position.y / 32) }) then
      rows[#rows + 1] = { entity = e, type = e.type, position = e.position }
    end
  end
  return rows
end
local registry_reads = 0
local holder_rows_read = 0
package.loaded["scripts.registry"] = {
  -- The registry's last read of each holder is its live content here.
  holders_with = function(item, position, cap, skip)
    registry_reads = registry_reads + 1
    local rows = {}
    for _, row in ipairs(own_entries(function(e) return HOLDER_TYPES[e.type] and (e.items[item] or 0) > 0 end)) do
      if not skip(row) then rows[#rows + 1] = row end
    end
    table.sort(rows, function(a, b)
      local da = (a.position.x - position.x) ^ 2 + (a.position.y - position.y) ^ 2
      local db = (b.position.x - position.x) ^ 2 + (b.position.y - position.y) ^ 2
      return da < db
    end)
    while #rows > cap do table.remove(rows) end
    holder_rows_read = holder_rows_read + #rows
    return rows
  end,
  machines = function(types)
    assert(#types == 1 and (types[1] == "mining-drill" or types[1] == "furnace"), "supply reads drills or furnaces")
    registry_reads = registry_reads + 1
    return own_entries(function(e) return e.type == types[1] end)
  end,
  holder_inventory = function(e) return STORES[e.type] and e.get_inventory() or e.get_output_inventory() end,
  holder_kind = function(e)
    return e.type == "cargo-landing-pad" and "landing_pad" or e.type == "container" and "chest" or "machine_output"
  end,
  nearest_holders = function(wanted, position)
    local out = {}
    for _, row in ipairs(own_entries(function(e) return HOLDER_TYPES[e.type] end)) do
      local d = (row.position.x - position.x) ^ 2 + (row.position.y - position.y) ^ 2
      for name in pairs(wanted) do
        if (row.entity.items[name] or 0) > 0 and (not out[name] or d < out[name]) then out[name] = d end
      end
    end
    return out
  end,
  stock_totals = function(names)
    local totals = {}
    for _, name in ipairs(names) do
      totals[name] = 0
      for _, row in ipairs(own_entries(function(e) return HOLDER_TYPES[e.type] end)) do
        totals[name] = totals[name] + (row.entity.items[name] or 0)
      end
    end
    return totals
  end,
}

local function at(position)
  for _, e in ipairs(world) do
    if e.valid and e.position.x == position.x and e.position.y == position.y then return e end
  end
end
local calls = {}
local function stub(kind, effect)
  return { start = function(task) calls[#calls + 1] = { kind = kind, task = task } end, tick = effect }
end
local function move(source, name, want)
  local n = math.min(want, source.items[name] or 0)
  source.items[name] = (source.items[name] or 0) - n
  inventory[name] = (inventory[name] or 0) + n
  body.position = { x = source.position.x, y = source.position.y }
  return n
end
package.loaded["scripts.actions.walk"] = stub("walk_to", function(task)
  body.position = { x = task.target.x, y = task.target.y }
  return { status = "done", detail = "arrived" }
end)
package.loaded["scripts.actions.pickup"] = stub("pickup", function(task)
  local n = move(at(task.target), task.item, task.count)
  return { status = n > 0 and "done" or "failed", detail = "picked " .. n }
end)
-- Crafts finish at once here unless a test puts output in the queue.
local crafting = {}
local craft_stub
craft_stub = stub("craft", function(task)
  local recipe = recipes[task.recipe]
  for _, ingredient in ipairs(recipe.ingredients) do
    if (inventory[ingredient.name] or 0) < ingredient.amount * task.count then
      return { status = "failed", detail = "missing " .. ingredient.name }
    end
  end
  for _, ingredient in ipairs(recipe.ingredients) do
    inventory[ingredient.name] = inventory[ingredient.name] - ingredient.amount * task.count
  end
  for _, product in ipairs(recipe.products) do
    inventory[product.name] = (inventory[product.name] or 0) + product.amount * task.count
  end
  task._craft = { started = task.count } -- the real runner's record of crafts begun
  return { status = "done", detail = "crafted" }
end)
craft_stub.queued = function(_, name) return crafting[name] or 0 end
craft_stub.awaits = function(_, name, count) return (inventory[name] or 0) < count and (crafting[name] or 0) > 0 end
package.loaded["scripts.actions.craft"] = craft_stub
package.loaded["scripts.actions.mine"] = stub("mine", function(task)
  local e = task.entity
  local product = e.prototype.mineable_properties.products[1]
  inventory[product.name] = (inventory[product.name] or 0) + (e.type == "resource" and task.count or product.amount)
  if e.type ~= "resource" then e.valid = false end
  return { status = "done", detail = "mined" }
end)

local supply = require("scripts.actions.supply")
supply.register_runner("extract", stub("extract", function(task)
  local source = at(task.target)
  local transfers = {}
  for name, count in pairs(task.items) do transfers[#transfers + 1] = { item = name, extracted = move(source, name, count) } end
  return { status = "done", detail = "took", outcome = { transfers = transfers, target = { name = source.name, type = source.type, position = source.position } } }
end))

local function run(task)
  supply.start(task)
  for _ = 1, 200 do
    local result = supply.tick(task)
    if result then return result end
  end
  error("supply did not finish")
end
local function reset()
  inventory, world, calls, queries = {}, {}, {}, {}
  body.position = { x = 0, y = 0 }
end

-- Already carried: nothing moves.
inventory["iron-plate"] = 10
local carried = run({ items = { { name = "iron-plate", count = 5 } } })
check(carried.status == "done" and #calls == 0 and carried.detail:match("already carried"),
  "get_items with enough carried does nothing physical")

-- Nearest chest first; a belt only when no chest or machine holds the item.
reset()
local far_chest = chest({ x = 20.5, y = 0.5 }, { ["iron-plate"] = 50 })
local near_chest = chest({ x = 5.5, y = 0.5 }, { ["iron-plate"] = 3 })
belt({ x = 1.5, y = 0.5 }, { ["iron-plate"] = 8 })
chest({ x = 200.5, y = 0.5 }, { ["iron-plate"] = 500 }) -- in uncharted land
local taken = run({ items = { { name = "iron-plate", count = 10 } } })
check(taken.status == "done" and inventory["iron-plate"] == 10 and calls[1].kind == "extract"
  and calls[1].task.target.x == 5.5 and calls[2].kind == "extract" and calls[2].task.target.x == 20.5
  and calls[2].task.items["iron-plate"] == 7 and near_chest.items["iron-plate"] == 0 and far_chest.items["iron-plate"] == 43,
  "get_items takes from the nearest charted chest, then the next, before any belt")
check(taken.outcome.code == "SUPPLIED" and taken.outcome.supplied.taken["iron-plate"] == 10
  and taken.detail == "carrying 10 iron-plate",
  "the outcome says where the items came from; the text says only what is carried (any item may be used anywhere)")
local bounded = true
for _, query in ipairs(queries) do
  if query.force and not (query.type == "transport-belt" and query.position and query.radius and query.radius <= 64) then
    bounded = false
  end
end
check(bounded, "chests and machines come from the registry; only belts are searched, near the body")

reset()
belt({ x = 3.5, y = 0.5 }, { coal = 6 })
local from_belt = run({ items = { { name = "coal", count = 4 } } })
check(from_belt.status == "done" and calls[1].kind == "pickup" and calls[1].task.count == 4 and inventory.coal == 4,
  "with no chest holding it, get_items picks the item up from an own belt")

-- Runs a supply task to its end and counts the ticks that read belts and
-- the most belt queries in one tick (each must stay a bounded query).
local function run_belts(task)
  local belt_ticks, most = 0, 0
  supply.start(task)
  for _ = 1, 400 do
    local queries_before = #queries
    local result = supply.tick(task)
    local in_tick = 0
    for index = queries_before + 1, #queries do
      local query = queries[index]
      if query.type == "transport-belt" then
        in_tick = in_tick + 1
        if not (query.limit <= 64 and query.radius <= 48) then in_tick = 99 end
      end
    end
    if in_tick > 0 then belt_ticks = belt_ticks + 1 end
    most = math.max(most, in_tick)
    if result then return result, belt_ticks, most end
  end
  error("supply did not finish")
end

-- More belts near the body than one query reads (the engine returns them in
-- chunk order up to the limit, like this mock's insertion order): the search
-- goes on cell by cell, nearest first, a few bounded queries per tick.
reset()
for x = -5, 4 do for y = -5, 4 do belt({ x = x + 0.5, y = y + 0.5 }, {}) end end
belt({ x = 20.5, y = 0.5 }, { coal = 6 })
local dense, _, dense_most = run_belts({ items = { { name = "coal", count = 4 } } })
check(dense.status == "done" and calls[1].kind == "pickup" and calls[1].task.target.x == 20.5 and inventory.coal == 4,
  "with more belts near the body than one query reads, get_items still finds the belt that holds the item")
check(dense_most <= 4, "the belt search runs at most four bounded belt queries per tick")

-- Every cell read in full: no belt within reach holds it, and reading every
-- cell takes a few ticks, not one per cell.
reset()
for x = -5, 4 do for y = -5, 4 do belt({ x = x + 0.5, y = y + 0.5 }, {}) end end
local read_all, read_all_ticks = run_belts({ items = { { name = "coal", count = 4 } } })
check(read_all.status == "failed" and read_all.detail:match("or belt holds it"),
  "a belt search that read every belt near the body says no belt holds the item")
check(read_all_ticks <= 10, "a belt search that finds nothing in a dense area takes a few ticks, not one per cell")

-- One 16-tile cell holds more belts than one query reads (a bus), and the
-- holding belt comes last in chunk order: the cell is split until it is read.
reset()
for x = 16, 31 do for y = 0, 15 do
  if not (x == 28 and y == 12) then belt({ x = x + 0.5, y = y + 0.5 }, {}) end
end end
belt({ x = 28.5, y = 12.5 }, { coal = 6 })
local bus, _, bus_most = run_belts({ items = { { name = "coal", count = 4 } } })
check(bus.status == "done" and calls[1].kind == "pickup" and calls[1].task.target.x == 28.5 and inventory.coal == 4,
  "a cell holding more belts than one query reads is split until the belt that holds the item is read")
check(bus_most <= 4, "splitting dense cells keeps at most four bounded belt queries per tick")

-- The same bus with no holding belt: every belt is read, so the reason may
-- say no belt holds it.
reset()
for x = 16, 31 do for y = 0, 15 do belt({ x = x + 0.5, y = y + 0.5 }, {}) end end
local bus_empty = run_belts({ items = { { name = "coal", count = 4 } } })
check(bus_empty.status == "failed" and bus_empty.detail:match("or belt holds it"),
  "a belt search that split every dense cell says no belt holds the item")

-- An insert never takes from its own target.
reset()
chest({ x = 2.5, y = 0.5 }, { coal = 20 })
local other = chest({ x = 9.5, y = 0.5 }, { coal = 20 })
local excluded = run({ items = { { name = "coal", count = 5 } }, exclude = { x = 2.5, y = 0.5 } })
check(excluded.status == "done" and calls[1].task.target.x == 9.5 and other.items.coal == 15,
  "auto-supply for an insert never takes from the insert's target")

-- Placeable items come by the stack, so a plan fetches them once.
reset()
chest({ x = 2.5, y = 0.5 }, { ["transport-belt"] = 150 })
local bulk = run({ items = { { name = "transport-belt", count = 1 } }, bulk = true })
check(bulk.status == "done" and inventory["transport-belt"] == 100, "bulk auto-supply takes up to a stack of a placeable item")

-- Space science dropped onto the landing pad is a store like a chest: taken
-- from the pad's main inventory.
reset()
local pad = add({ type = "cargo-landing-pad", name = "cargo-landing-pad", position = { x = 6, y = 6 },
  items = { ["iron-plate"] = 40 } })
pad.get_inventory = function() return holder(pad.items) end
local from_pad = run({ items = { { name = "iron-plate", count = 30 } } })
check(from_pad.status == "done" and calls[1].kind == "extract" and calls[1].task.target.x == 6
  and calls[1].task.inventory == "main" and pad.items["iron-plate"] == 10 and inventory["iron-plate"] == 30,
  "get_items takes from a cargo landing pad's main inventory")

-- Crafting supplies its ingredients the same way (intermediates follow).
reset()
chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 50 })
local gears = run({ items = { { name = "iron-gear-wheel", count = 5 } } })
check(gears.status == "done" and inventory["iron-gear-wheel"] == 5 and inventory["iron-plate"] == 0
  and calls[1].kind == "extract" and calls[1].task.items["iron-plate"] == 10
  and calls[2].kind == "craft" and calls[2].task.count == 5 and gears.outcome.supplied.crafted["iron-gear-wheel"] == 5,
  "get_items crafts an item after fetching exactly its ingredients")

-- Hand-gathering a raw resource.
reset()
local ore = natural("resource", "iron-ore", { x = 6.5, y = 0.5 }, { { name = "iron-ore", amount = 1 } })
local gathered = run({ items = { { name = "iron-ore", count = 7 } } })
check(gathered.status == "done" and calls[1].kind == "mine" and calls[1].task.entity == ore and calls[1].task.count == 7
  and inventory["iron-ore"] == 7 and gathered.outcome.supplied.gathered["iron-ore"] == 7,
  "get_items hand-mines a resource no own drill produces")
-- The only drill feeds its furnace: none of its ore can be taken, so the
-- body hand-gathers ore the drill and furnace do not stand on.
local function box(x1, y1, x2, y2) return { left_top = { x = x1, y = y1 }, right_bottom = { x = x2, y = y2 } } end
local function drill_on_ore(drop_target, drop_position)
  local under = natural("resource", "iron-ore", { x = 30.5, y = 0.5 }, { { name = "iron-ore", amount = 1 } })
  return add({ type = "mining-drill", name = "burner-mining-drill", position = { x = 30, y = 0 },
    bounding_box = box(29, -1, 31, 1), mining_target = under, drop_target = drop_target, drop_position = drop_position })
end
reset()
local fed = add({ type = "furnace", name = "stone-furnace", position = { x = 31, y = -2 }, items = {},
  bounding_box = box(30, -3, 32, -1) })
fed.get_output_inventory = function() return holder(fed.items) end
natural("resource", "iron-ore", { x = 30.5, y = -1.5 }, { { name = "iron-ore", amount = 1 } }) -- under the furnace
local free_ore = natural("resource", "iron-ore", { x = 27.5, y = 0.5 }, { { name = "iron-ore", amount = 1 } })
drill_on_ore(fed, { x = 30.5, y = -1.3 })
body.position = { x = 31, y = 2 }
local drill_gathered = run({ items = { { name = "iron-ore", count = 7 } } })
check(drill_gathered.status == "done" and #calls == 1 and calls[1].kind == "mine" and calls[1].task.entity == free_ore
  and calls[1].task.count == 7 and inventory["iron-ore"] == 7 and drill_gathered.outcome.supplied.gathered["iron-ore"] == 7,
  "ore an own drill mines into its furnace is hand-gathered from a tile no own building covers")

-- More covered ore tiles than one tick checks lie nearer than a free one:
-- the search resumes next tick, never hands back an unchecked tile, and
-- checks each tile once.
reset()
add({ type = "lab", name = "lab", position = { x = 4.5, y = 2 }, bounding_box = box(2, 0, 7, 4) })
for x = 2.5, 6.5 do for y = 0.5, 3.5 do natural("resource", "iron-ore", { x = x, y = y }, { { name = "iron-ore", amount = 1 } }) end end
local far_free = natural("resource", "iron-ore", { x = 10.5, y = 0.5 }, { { name = "iron-ore", amount = 1 } })
local wide_gathered = run({ items = { { name = "iron-ore", count = 7 } } })
local point_checks = 0
for _, q in ipairs(queries) do if q.force and q.position and not q.radius then point_checks = point_checks + 1 end end
check(wide_gathered.status == "done" and #calls == 1 and calls[1].kind == "mine" and calls[1].task.entity == far_free
  and inventory["iron-ore"] == 7 and point_checks == 21,
  "more than one tick's worth of covered ore is passed over across ticks before free ore is hand-gathered")

-- With no uncovered ore in reach the shortfall names the drill.
reset()
drill_on_ore(nil, nil)
body.position = { x = 31, y = 2 }
local drill_short = run({ items = { { name = "iron-ore", count = 7 } } })
check(drill_short.status == "failed" and #calls == 0 and drill_short.outcome.code == "SUPPLY_SHORTFALL"
  and drill_short.outcome.missing[1].missing == 7
  and drill_short.detail:match("1 own mining drill%(s%) produce it but none of their output can be taken now")
  and drill_short.detail:match("none within 64 tiles to hand%-gather"),
  "ore only under an own drill is never hand-mined; the shortfall names the drill")

-- A drill with no drop target leaves its ore on the ground: taken there
-- before anything is hand-gathered.
reset()
natural("resource", "iron-ore", { x = 2.5, y = 0.5 }, { { name = "iron-ore", amount = 1 } })
drill_on_ore(nil, { x = 30.5, y = -1.3 })
local loose = add({ type = "item-entity", name = "item-on-ground", position = { x = 30.5, y = -1.3 }, force = neutral,
  items = { ["iron-ore"] = 1 }, stack = { valid_for_read = true, name = "iron-ore", count = 1 } })
local dropped = run({ items = { { name = "iron-ore", count = 3 } } })
check(dropped.status == "done" and calls[1].kind == "pickup" and calls[1].task.target.x == 30.5
  and calls[1].task.target.y == -1.3 and calls[1].task.count == 1 and loose.items["iron-ore"] == 0
  and calls[2].kind == "mine" and calls[2].task.count == 2 and inventory["iron-ore"] == 3
  and dropped.outcome.supplied.taken["iron-ore"] == 1 and dropped.outcome.supplied.gathered["iron-ore"] == 2,
  "get_items takes the loose ore at an own drill's drop position, then hand-gathers the rest")

reset()
local tree = natural("tree", "tree-01", { x = 3.5, y = 3.5 }, { { name = "wood", amount = 4 } })
local second_tree = natural("tree", "tree-04", { x = 9.5, y = 3.5 }, { { name = "wood", amount = 4 } })
local wood = run({ items = { { name = "wood", count = 6 } } })
check(wood.status == "done" and inventory.wood == 8 and calls[1].task.entity == tree
  and calls[2].task.entity == second_tree and calls[2].task.count == 1 and #calls == 2,
  "wood is gathered tree by tree")

-- A forest never means a large read: gathering asks the engine only for the
-- names that yield the item, a bounded number at a time; an item nothing
-- natural yields makes no natural query at all.
reset()
for i = 1, 3000 do natural("tree", "tree-0" .. (1 + i % 4), { x = 2.5 + i % 60, y = 2.5 + math.floor(i / 60) },
  { { name = "wood", amount = 4 } }) end
local function natural_reads()
  local reads = { queries = 0, typed = 0 }
  for _, q in ipairs(queries) do
    if q.position and type(q.name) == "table" then
      reads.queries = reads.queries + 1
      if q.type ~= nil or not q.limit or q.limit > 100 then reads.typed = reads.typed + 1 end
    end
  end
  return reads
end
local no_plate = run({ items = { { name = "iron-plate", count = 5 } } })
check(no_plate.status == "failed" and natural_reads().queries == 0,
  "an item nothing natural yields (iron plate) makes no natural query in a forest")
queries = {}
local no_stone = run({ items = { { name = "stone", count = 5 } } })
local tree_named = false
for _, q in ipairs(queries) do
  for _, name in ipairs(type(q.name) == "table" and q.name or {}) do if name:match("^tree") then tree_named = true end end
end
check(no_stone.status == "failed" and natural_reads().queries > 0 and not tree_named and no_stone.detail:match("none within 64 tiles"),
  "stone with only trees around asks only for rocks, never reads the trees")
queries = {}
local forest_wood = run({ items = { { name = "wood", count = 4 } } })
local reads = natural_reads()
check(forest_wood.status == "done" and reads.queries >= 1 and reads.typed == 0,
  "wood in a forest reads trees by name, at most 100 per query")
reset()
natural("resource", "uranium-ore", { x = 4.5, y = 0.5 }, { { name = "uranium-ore", amount = 1 } })
local acid = run({ items = { { name = "uranium-ore", count = 1 } } })
check(acid.status == "failed" and #calls == 0 and natural_reads().queries == 0,
  "a resource that needs a fluid to mine is never hand-gathered")

-- One source scan per tick: a nested craft chain with nothing stored spreads
-- its registry, belt, drill and natural searches over ticks.
reset()
recipes["electronic-circuit"] = { name = "electronic-circuit", enabled = true, category = "crafting",
  ingredients = { { type = "item", name = "iron-plate", amount = 1 }, { type = "item", name = "copper-cable", amount = 3 } },
  products = { { type = "item", name = "electronic-circuit", amount = 1 } } }
recipes["copper-cable"] = { name = "copper-cable", enabled = true, category = "crafting",
  ingredients = { { type = "item", name = "copper-plate", amount = 1 } },
  products = { { type = "item", name = "copper-cable", amount = 2 } } }
prototypes.item["electronic-circuit"] = { stack_size = 200 }
prototypes.item["copper-cable"] = { stack_size = 200 }
prototypes.item["copper-plate"] = { stack_size = 100 }
natural("resource", "iron-ore", { x = 6.5, y = 0.5 }, { { name = "iron-ore", amount = 1 } })
local chain = { items = { { name = "electronic-circuit", count = 2 } } }
supply.start(chain)
local most_scans, natural_with_other, ticks = 0, false, 0
for _ = 1, 200 do
  local reads_before, queries_before = registry_reads, #queries
  local result = supply.tick(chain)
  ticks = ticks + 1
  local belt_queries, natural_queries = 0, 0
  for index = queries_before + 1, #queries do
    if queries[index].type == "transport-belt" then belt_queries = belt_queries + 1
    elseif type(queries[index].name) == "table" then natural_queries = natural_queries + 1 end
  end
  local scans = registry_reads - reads_before + belt_queries
  most_scans = math.max(most_scans, scans + (natural_queries > 0 and 1 or 0))
  if natural_queries > 0 and scans > 0 then natural_with_other = true end
  if result then break end
end
check(most_scans == 1 and not natural_with_other and ticks > 4,
  "a circuit -> plate/cable -> copper chain runs at most one registry, belt, drill or natural scan per tick (" .. ticks .. " ticks)")
recipes["electronic-circuit"], recipes["copper-cable"] = nil, nil

-- Holders are read live only where the registry's stock says the item is:
-- none of it anywhere walks no holder, and of many holders only the nearest
-- four that held it are read.
reset()
for i = 1, 30 do chest({ x = 2.5 + i, y = 4.5 }, { ["iron-plate"] = 10 }) end
local live_reads = 0
for _, e in ipairs(world) do
  local get_inventory = e.get_inventory
  e.get_inventory = function(...) live_reads = live_reads + 1; return get_inventory(...) end
end
local walks_before = registry_reads
prototypes.item["copper-ore"] = prototypes.item["copper-ore"] or { stack_size = 50 }
local nothing = { items = { { name = "copper-ore", count = 1 } } }
supply.start(nothing)
supply.tick(nothing)
check(registry_reads == walks_before and live_reads == 0, "an item no holder held walks no holder")
local rows_before = holder_rows_read
local plates = { items = { { name = "iron-plate", count = 5 } } }
supply.start(plates)
supply.tick(plates)
check(holder_rows_read - rows_before == 4 and live_reads == 4 and calls[#calls].kind == "extract"
  and calls[#calls].task.target.x == 3.5, "of 30 holders only the nearest 4 are read live")

-- A take never asks for more than the inventory has room for.
reset()
local room = 30
body.get_main_inventory = function() return { get_insertable_count = function() return room end } end
chest({ x = 2.5, y = 0.5 }, { ["iron-plate"] = 100 })
run({ items = { { name = "iron-plate", count = 100 } } })
check(calls[1].kind == "extract" and calls[1].task.items["iron-plate"] == 30,
  "a take asks only for what fits in the inventory")
reset()
room = 0
chest({ x = 2.5, y = 0.5 }, { ["iron-plate"] = 100 })
local full = run({ items = { { name = "iron-plate", count = 10 } } })
check(#calls == 0 and full.status == "failed" and full.detail:match("not looked for: inventory full %(0 free%)")
  and not full.detail:match("no own chest") and full.outcome.shortfall[1].inventory_full == true
  and supply.inventory_full(full),
  "with a full inventory no source is visited and the shortfall says it looked for none, not that none holds it")
body.get_main_inventory = function()
  return { get_insertable_count = function() return 0 end, count_empty_stacks = function() return 0 end }
end
do
  reset()
  chest({ x = 2.5, y = 0.5 }, { ["iron-plate"] = 100 })
  local full_slots = run({ items = { { name = "iron-plate", count = 10 } } })
  check(full_slots.outcome.shortfall[1].free_slots == 0 and full_slots.detail:match("inventory full %(0 free%)"),
    "a full-inventory shortfall row carries the free slots it read")
end
body.get_main_inventory = function() return stacks.view(inventory, function() return 1000 end) end

-- A full inventory can still hand-craft from carried ingredients: native
-- consumption may free the result slot. Taking from a holder still cannot.
do
  reset()
  inventory["iron-plate"] = 2
  body.get_main_inventory = function() return { get_insertable_count = function() return 0 end } end
  body.get_craftable_count = function(name)
    return name == "iron-gear-wheel" and math.floor((inventory["iron-plate"] or 0) / 2) or 0
  end
  local full_craft = run({ items = { { name = "iron-gear-wheel", count = 1 } } })
  check(full_craft.status == "done" and inventory["iron-plate"] == 0 and inventory["iron-gear-wheel"] == 1,
    "a full-inventory supply uses the shared craft action when carried ingredients can be consumed")
  body.get_craftable_count = nil
  body.get_main_inventory = function() return stacks.view(inventory, function() return 1000 end) end
end

-- Smelted items are not hand-craftable: the shortfall names why.
reset()
chest({ x = 2.5, y = 0.5 }, { ["iron-plate"] = 2 })
local short = run({ items = { { name = "iron-plate", count = 5 } } })
check(short.status == "partial" and inventory["iron-plate"] == 2 and short.outcome.missing[1].missing == 3
  and short.detail:match("cannot be hand%-crafted %(smelting%)"),
  "a partial supply is partial and names the missing count and why")
check(short.outcome.missing[1].rate_per_min == nil and not short.detail:match("own machines make"),
  "no producing line: the shortfall promises nothing")

-- Own lines that make a missing item say when the rest can be fetched.
reset()
local autonomy = require("scripts.autonomy")
local producing = autonomy.producing
autonomy.producing = function(item) if item == "iron-plate" then return 1.5, 1 end return 0, 0 end
chest({ x = 2.5, y = 0.5 }, { ["iron-plate"] = 2 })
local expected = run({ items = { { name = "iron-plate", count = 5 } } })
autonomy.producing = producing
check(expected.status == "partial" and inventory["iron-plate"] == 2 and expected.outcome.missing[1].rate_per_min == 1.5
  and expected.outcome.missing[1].expected_minutes == 2
  and expected.detail:match("own machines make iron%-plate at 1%.5/min %(the missing 3 in about 2"),
  "a partial get_items carries what exists and says when own machines make the rest")

-- Output still in the crafting queue counts as supplied: never made twice.
reset()
crafting["iron-gear-wheel"] = 5
local in_queue = run({ items = { { name = "iron-gear-wheel", count = 5 } } })
check(in_queue.status == "done" and #calls == 0 and in_queue.detail:match("still in the crafting queue: 5 iron%-gear%-wheel"),
  "get_items counts gears still in the crafting queue and crafts none")
reset()
crafting["iron-gear-wheel"] = 3
chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 50 })
local topped = run({ items = { { name = "iron-gear-wheel", count = 5 } } })
check(topped.status == "done" and calls[1].kind == "extract" and calls[1].task.items["iron-plate"] == 4
  and calls[2].kind == "craft" and calls[2].task.count == 2,
  "get_items crafts only what the queue does not already make")
crafting = {}

-- A count over one round's 100 crafts is fetched and queued again in later
-- rounds; past the round cap the shortfall states the cap, never "every
-- source ran dry".
do
  local function crafts_of(list)
    local out = {}
    for _, call in ipairs(list) do if call.kind == "craft" then out[#out + 1] = call.task.count end end
    return table.concat(out, ",")
  end
  reset()
  chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 600 })
  local many = run({ items = { { name = "iron-gear-wheel", count = 250 } } })
  check(many.status == "done" and inventory["iron-gear-wheel"] == 250 and crafts_of(calls) == "100,100,50"
    and not many.detail:match("ran dry"),
    "get_items crafts a count over one round's 100 crafts in further rounds")
  reset()
  chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 3000 })
  local capped = run({ items = { { name = "iron-gear-wheel", count = 1050 } } })
  check(capped.status == "partial" and inventory["iron-gear-wheel"] == 1000 and capped.outcome.missing[1].missing == 50
    and capped.detail:match("hand%-crafting queued 1000 of 1050 crafts: get_items queues at most 100 crafts per round and 10 rounds per item")
    and not capped.detail:match("ran dry"),
    "get_items past its craft rounds states the cap as a fact")
  -- A round that queued fewer crafts than it asked for (here the stub
  -- queues none for want of plates) starts no further round.
  reset()
  chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 250 })
  local short_round = run({ items = { { name = "iron-gear-wheel", count = 250 } } })
  check(short_round.status == "partial" and crafts_of(calls) == "100,100" and inventory["iron-gear-wheel"] == 100,
    "get_items stops its craft rounds once the ingredients run short")
end

-- Shared ingredients: plates a recipe needs directly and through its gears
-- and pipes are all fetched, from furnace outputs, and nothing is left over.
local early_recipes = {
  ["pipe"] = { { "iron-plate", 1 } },
  ["steam-engine"] = { { "iron-gear-wheel", 8 }, { "pipe", 5 }, { "iron-plate", 10 } },
  ["copper-cable"] = { { "copper-plate", 1 } },
  ["electronic-circuit"] = { { "iron-plate", 1 }, { "copper-cable", 3 } },
  ["transport-belt"] = { { "iron-plate", 1 }, { "iron-gear-wheel", 1 } },
  ["lab"] = { { "electronic-circuit", 10 }, { "iron-gear-wheel", 10 }, { "transport-belt", 4 } },
  ["inserter"] = { { "electronic-circuit", 1 }, { "iron-gear-wheel", 1 }, { "iron-plate", 1 } },
  ["assembling-machine-1"] = { { "electronic-circuit", 3 }, { "iron-gear-wheel", 5 }, { "iron-plate", 9 } },
}
local yields_two = { ["copper-cable"] = true, ["transport-belt"] = true }
for name, ingredients in pairs(early_recipes) do
  local list = {}
  for _, row in ipairs(ingredients) do list[#list + 1] = { type = "item", name = row[1], amount = row[2] } end
  recipes[name] = { name = name, enabled = true, category = "crafting", ingredients = list,
    products = { { type = "item", name = name, amount = yields_two[name] and 2 or 1 } } }
  prototypes.item[name] = prototypes.item[name] or { stack_size = 50 }
end
prototypes.item["copper-plate"] = prototypes.item["copper-plate"] or { stack_size = 100 }
local function furnace_output(position, items)
  local f = add({ type = "furnace", name = "stone-furnace", position = position, items = items,
    prototype = { crafting_categories = { smelting = true } } })
  f.get_output_inventory = function() return holder(f.items) end
  return f
end

reset()
local iron_out = furnace_output({ x = 4, y = 0 }, { ["iron-plate"] = 31 })
local engine = run({ items = { { name = "steam-engine", count = 1 } } })
check(engine.status == "done" and inventory["steam-engine"] == 1 and iron_out.items["iron-plate"] == 0
  and (inventory["iron-plate"] or 0) == 0 and engine.outcome.supplied.taken["iron-plate"] == 31,
  "a steam engine fetches the 31 plates it needs directly and through gears and pipes (" .. engine.detail .. ")")

reset()
iron_out = furnace_output({ x = 4, y = 0 }, { ["iron-plate"] = 93 })
local copper_out = furnace_output({ x = 8, y = 0 }, { ["copper-plate"] = 21 })
local starter = run({ items = { { name = "steam-engine", count = 1 }, { name = "lab", count = 1 },
  { name = "inserter", count = 1 }, { name = "assembling-machine-1", count = 1 } } })
check(starter.status == "done" and inventory["steam-engine"] == 1 and inventory.lab == 1 and inventory.inserter == 1
  and inventory["assembling-machine-1"] == 1 and iron_out.items["iron-plate"] == 0
  and copper_out.items["copper-plate"] == 0,
  "an engine, lab, inserter and assembler sharing plates, gears and circuits come from just enough plates ("
    .. starter.detail .. ")")

reset()
chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 50 })
local both = run({ items = { { name = "iron-plate", count = 10 }, { name = "iron-gear-wheel", count = 5 } } })
check(both.status == "done" and inventory["iron-plate"] == 10 and inventory["iron-gear-wheel"] == 5,
  "plates wanted themselves are still carried after the gears wanted alongside are crafted from more plates")
reset()
chest({ x = 4.5, y = 0.5 }, { ["iron-plate"] = 50 })
local resumed = { items = { { name = "iron-gear-wheel", count = 3 } } }
supply.start(resumed)
resumed._claims, resumed._stack[1].path = nil, nil -- begun before claims existed
local resumed_result
for _ = 1, 50 do resumed_result = supply.tick(resumed); if resumed_result then break end end
check(resumed_result and resumed_result.status == "done" and inventory["iron-gear-wheel"] == 3,
  "a supply begun before claims existed still finishes on its frame counts")
for name in pairs(early_recipes) do recipes[name] = nil end

-- Smelting: plates nothing holds and no hand recipe makes come from an own
-- furnace: ore and fuel in, wait by it, plates out.
reset()
chest({ x = 3.5, y = 0.5 }, { ["iron-ore"] = 20, coal = 10 })
local furnace = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = {},
  prototype = { crafting_categories = { smelting = true } } })
local source, fuel, smelting = {}, {}, 0
local function count_of(book) return function(name)
  if name then return book[name] or 0 end
  local total = 0; for _, n in pairs(book) do total = total + n end; return total
end end
furnace.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of(source) } end
  if id == defines.inventory.furnace_result then return { get_item_count = count_of(furnace.items) } end
end
furnace.get_output_inventory = function() return holder(furnace.items) end
furnace.get_fuel_inventory = function() return { is_empty = function() return (fuel.coal or 0) == 0 end } end
furnace.is_crafting = function() return smelting > 0 end
supply.register_runner("insert", stub("insert", function(task)
  for name, count in pairs(task.items) do
    local book = name == "coal" and fuel or source
    book[name] = (book[name] or 0) + count
    inventory[name] = inventory[name] - count
  end
  return { status = "done", detail = "inserted", outcome = { transfers = {} } }
end))
-- A plate every 10 ticks while ore and fuel are in.
local function smelt_tick()
  if (source["iron-ore"] or 0) > 0 and (fuel.coal or 0) > 0 then
    smelting = smelting + 1
    if smelting >= 10 then
      smelting, source["iron-ore"] = 0, source["iron-ore"] - 1
      furnace.items["iron-plate"] = (furnace.items["iron-plate"] or 0) + 1
    end
  end
end
local smelt_task = { items = { { name = "iron-plate", count = 5 } } }
supply.start(smelt_task)
local smelted
for _ = 1, 400 do
  smelted = supply.tick(smelt_task)
  if smelted then break end
  game.tick = game.tick + 1
  smelt_tick()
end
local kinds = {}
for _, call in ipairs(calls) do kinds[#kinds + 1] = call.kind end
check(smelted and smelted.status == "done" and inventory["iron-plate"] == 5 and smelted.outcome.supplied.smelted["iron-plate"] == 5,
  "get_items smelts iron plates through an own furnace when nothing holds them")
check(table.concat(kinds, ",") == "extract,extract,insert,extract" and calls[3].task.items["iron-ore"] == 5
  and calls[3].task.items.coal == 5 and calls[3].task.target.x == 6 and calls[4].task.items["iron-plate"] == 5,
  "the body fetches the ore and fuel, loads the furnace, waits, then takes the plates")
-- The deadline starts once the load is in: a long walk to the furnace is
-- not smelting time.
reset()
chest({ x = 3.5, y = 0.5 }, { ["iron-ore"] = 20, coal = 10 })
local far = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = {},
  prototype = { crafting_categories = { smelting = true } } })
local far_source, far_fuel = {}, 0
far.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of(far_source) } end
  return { get_item_count = count_of(far.items) }
end
far.get_output_inventory = function() return holder(far.items) end
far.get_fuel_inventory = function() return { is_empty = function() return far_fuel == 0 end } end
far.is_crafting = function() return (far_source["iron-ore"] or 0) > 0 and far_fuel > 0 end
local walked = 0
supply.register_runner("insert", stub("insert", function(task)
  walked = walked + 1
  if walked < 3000 then return nil end
  for name, count in pairs(task.items) do
    if name == "coal" then far_fuel = far_fuel + count else far_source[name] = (far_source[name] or 0) + count end
    inventory[name] = inventory[name] - count
  end
  return { status = "done", detail = "inserted", outcome = { transfers = {} } }
end))
local far_task = { items = { { name = "iron-plate", count = 2 } } }
supply.start(far_task)
local far_result
for _ = 1, 8000 do
  far_result = supply.tick(far_task)
  if far_result then break end
  game.tick = game.tick + 1
  if far.is_crafting() and game.tick % 10 == 0 then
    far_source["iron-ore"] = far_source["iron-ore"] - 1
    far.items["iron-plate"] = (far.items["iron-plate"] or 0) + 1
  end
end
check(far_result and far_result.status == "done" and walked >= 3000,
  "a long walk to the furnace does not use up the smelt wait")

-- The wait ends by its deadline even while the furnace's counts keep moving
-- the way the body's own load would (the ore slowly goes, no plate shows).
reset()
chest({ x = 3.5, y = 0.5 }, { ["iron-ore"] = 20, coal = 10 })
local churn = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = {},
  prototype = { crafting_categories = { smelting = true } } })
local churn_source, loaded = {}, false
churn.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of(churn_source) } end
  return { get_item_count = count_of(churn.items) }
end
churn.get_output_inventory = function() return holder(churn.items) end
churn.get_fuel_inventory = function() return { is_empty = function() return loaded end } end
churn.is_crafting = function() return loaded end
supply.register_runner("insert", stub("insert", function(task)
  for name, count in pairs(task.items) do
    if name ~= "coal" then churn_source[name] = (churn_source[name] or 0) + count end
    inventory[name] = inventory[name] - count
  end
  return { status = "done", detail = "inserted", outcome = { transfers = {} } }
end))
local churn_task = { items = { { name = "iron-plate", count = 5 } } }
supply.start(churn_task)
local churned, waited = nil, 0
for _ = 1, 40000 do
  churned = supply.tick(churn_task)
  if churned then break end
  game.tick, waited = game.tick + 1, waited + 1
  if (churn_source["iron-ore"] or 0) > 0 then loaded = true end
  if loaded and game.tick % 500 == 0 and churn_source["iron-ore"] > 0 then
    churn_source["iron-ore"] = churn_source["iron-ore"] - 1
  end
end
check(churned and churned.status ~= "done" and waited > 700 and waited < 20000
  and churned.detail:match("made none of this load in time"),
  "a smelt wait whose counts keep moving ends by its deadline (" .. waited .. " ticks)")

-- A line that starts feeding or emptying the furnace after the body loaded
-- it ends the wait at once (its counts move against the body's load): the
-- plates made so far are taken and the furnace is never loaded again.
reset()
chest({ x = 3.5, y = 0.5 }, { ["iron-ore"] = 60, coal = 10 })
local fed_line = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = {},
  unit_number = 41, prototype = { crafting_categories = { smelting = true } } })
local fed_source, fed_loaded, fed_loads = {}, nil, 0
fed_line.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of(fed_source) } end
  return { get_item_count = count_of(fed_line.items) }
end
fed_line.get_output_inventory = function() return holder(fed_line.items) end
fed_line.get_fuel_inventory = function() return { is_empty = function() return fed_loaded == nil end } end
fed_line.is_crafting = function() return fed_loaded ~= nil end
supply.register_runner("insert", stub("insert", function(task)
  if task.target.x == 6 then fed_loads = fed_loads + 1 end
  for name, count in pairs(task.items) do
    if name ~= "coal" then fed_source[name] = (fed_source[name] or 0) + count end
    inventory[name] = inventory[name] - count
  end
  fed_loaded = fed_loaded or game.tick
  return { status = "done", detail = "inserted", outcome = { transfers = {} } }
end))
local fed_task = { items = { { name = "iron-plate", count = 50 } } }
supply.start(fed_task)
local fed_result
for _ = 1, 4000 do
  fed_result = supply.tick(fed_task)
  if fed_result or (fed_loaded and game.tick - fed_loaded >= 3000) then break end
  game.tick = game.tick + 1
  if fed_loaded then
    -- A plate every 96 ticks. From ten seconds on the line's input inserter
    -- tops the source up, and soon after its output inserter takes every
    -- plate, so the counts keep moving and the load never visibly finishes.
    local since = game.tick - fed_loaded
    if since >= 600 and since % 30 == 0 then fed_source["iron-ore"] = (fed_source["iron-ore"] or 0) + 1 end
    if since % 96 == 0 and fed_source["iron-ore"] > 0 then
      fed_source["iron-ore"] = fed_source["iron-ore"] - 1
      fed_line.items["iron-plate"] = (fed_line.items["iron-plate"] or 0) + 1
    end
    if since >= 700 and since % 60 == 0 then fed_line.items["iron-plate"] = 0 end
  end
end
check(fed_result and fed_result.status ~= "done" and fed_loads == 1 and inventory["iron-plate"] == 6
  and fed_result.detail:match("missing 44 iron%-plate")
  and fed_result.detail:match("no own furnace is free to smelt it %(smelting%); a line feeds or empties the one it loaded"),
  "a furnace a line starts feeding or emptying ends the smelt wait and is not loaded again ("
    .. tostring(fed_result and fed_result.detail) .. ")")

-- A line that only empties the furnace (an output inserter, no feed) ends
-- the wait at the first poll that sees fewer plates, though its ore keeps
-- going down the way the body's own load would.
reset()
chest({ x = 3.5, y = 0.5 }, { ["iron-ore"] = 60, coal = 10 })
local emptied = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = {},
  unit_number = 42, prototype = { crafting_categories = { smelting = true } } })
local emptied_source, emptied_loaded, emptied_loads, emptied_drop = {}, nil, 0, nil
emptied.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of(emptied_source) } end
  return { get_item_count = count_of(emptied.items) }
end
emptied.get_output_inventory = function() return holder(emptied.items) end
emptied.get_fuel_inventory = function() return { is_empty = function() return emptied_loaded == nil end } end
emptied.is_crafting = function() return emptied_loaded ~= nil and (emptied_source["iron-ore"] or 0) > 0 end
supply.register_runner("insert", stub("insert", function(task)
  if task.target.x == 6 then emptied_loads = emptied_loads + 1 end
  for name, count in pairs(task.items) do
    if name ~= "coal" then emptied_source[name] = (emptied_source[name] or 0) + count end
    inventory[name] = inventory[name] - count
  end
  emptied_loaded = emptied_loaded or game.tick
  return { status = "done", detail = "inserted", outcome = { transfers = {} } }
end))
local emptied_task = { items = { { name = "iron-plate", count = 50 } } }
supply.start(emptied_task)
local emptied_result
for _ = 1, 8000 do
  emptied_result = supply.tick(emptied_task)
  if emptied_result then break end
  game.tick = game.tick + 1
  if emptied_loaded then
    -- A plate every 96 ticks; from 400 ticks on the output inserter takes
    -- every plate each second.
    local since = game.tick - emptied_loaded
    if since % 96 == 0 and emptied_source["iron-ore"] > 0 then
      emptied_source["iron-ore"] = emptied_source["iron-ore"] - 1
      emptied.items["iron-plate"] = (emptied.items["iron-plate"] or 0) + 1
    end
    if since >= 400 and since % 60 == 0 and (emptied.items["iron-plate"] or 0) > 0 then
      emptied.items["iron-plate"] = 0
      emptied_drop = emptied_drop or game.tick
    end
  end
end
local emptied_after = emptied_drop and game.tick - emptied_drop
check(emptied_result and emptied_result.status ~= "done" and emptied_loads == 1 and emptied_after
  and emptied_after <= 30 and emptied_result.detail:match("a line feeds or empties"),
  "a furnace a line only empties ends the smelt wait at the next poll (" .. tostring(emptied_after) .. " ticks after: "
    .. tostring(emptied_result and emptied_result.detail) .. ")")

-- A furnace a line feeds and empties (crafting, ore in its source) is never
-- picked: its counts keep moving while the body's own plates never show.
reset()
local line_furnace = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = {},
  prototype = { crafting_categories = { smelting = true } } })
line_furnace.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of({ ["iron-ore"] = 3 }) } end
  return { get_item_count = count_of(line_furnace.items) }
end
line_furnace.get_output_inventory = function() return holder(line_furnace.items) end
line_furnace.is_crafting = function() return true end
local fed = run({ items = { { name = "iron-plate", count = 5 } } })
check(fed.status == "failed" and fed.detail:match("no own furnace is free to smelt it"),
  "a furnace a line keeps feeding is not free to smelt the body's ore")
reset()
local busy = add({ type = "furnace", name = "stone-furnace", position = { x = 6, y = 0 }, items = { ["copper-plate"] = 3 },
  prototype = { crafting_categories = { smelting = true } } })
busy.get_inventory = function(id)
  if id == defines.inventory.furnace_source then return { get_item_count = count_of({}) } end
  return { get_item_count = count_of(busy.items) }
end
busy.get_output_inventory = function() return holder(busy.items) end
local no_free = run({ items = { { name = "iron-plate", count = 5 } } })
check(no_free.status == "failed" and no_free.detail:match("no own furnace is free to smelt it"),
  "a furnace holding another product is never loaded; the shortfall says so")

-- Fuel: what the body carries first, then own stock, in fuel order.
reset()
chest({ x = 3.5, y = 0.5 }, { wood = 12 })
local fuel_name, fuel_total = supply.fuel_item(body)
check(fuel_name == "wood" and fuel_total == 12, "the fuel is the first fuel carried or stored")
inventory.coal = 2
fuel_name, fuel_total = supply.fuel_item(body)
check(fuel_name == "coal" and fuel_total == 2, "coal comes before wood")

-- Plan step validation.
check(not pcall(supply.action.validate, { item = "coal", count = 0 }, 1)
  and not pcall(supply.action.validate, { count = 3 }, 1) and pcall(supply.action.validate, { item = "coal", count = 3 }, 1),
  "get_items steps need an item and a positive integer count")
check(supply.action.make_task({ item = "coal", count = 3 }).items[1].count == 3, "a get_items step becomes a supply task")

-- Auto-clear: trees and rocks in a footprint are mined before placement.
reset()
local build = require("scripts.actions.build")
local blocking_tree = natural("tree", "tree-02", { x = 10.5, y = 10.5 }, { { name = "wood", amount = 4 } })
local far_tree = natural("tree", "tree-03", { x = 14.5, y = 10.5 }, { { name = "wood", amount = 4 } })
local place = { id = 7, item = "stone-furnace", position = { x = 11, y = 11 } }
local proto = prototypes.item["stone-furnace"].place_result
check(build.clear_footprint(place, body, proto, place.position, 0) == nil and place._clear.entity == blocking_tree
  and place._clear.id == 7, "a tree in the footprint is mined first, by the owning task")
check(build.clear_footprint(place, body, proto, place.position, 0) == "ok" and not blocking_tree.valid and far_tree.valid
  and inventory.wood == 4, "once the footprint is clear, placement goes on; trees outside it stay")
local kept = { id = 8, item = "stone-furnace", position = { x = 14, y = 11 }, auto_clear = false }
check(build.clear_footprint(kept, body, proto, kept.position, 0) == "ok" and far_tree.valid, "auto_clear=false leaves trees")
-- The game refuses a placement whose box only touches a tree's box edge on
-- edge, so such a tree is cleared too.
local touching = natural("tree", "tree-02", { x = 22.3, y = 11 }, { { name = "wood", amount = 4 } })
touching.bounding_box = { left_top = { x = 21.9, y = 10.6 }, right_bottom = { x = 22.7, y = 11.4 } }
local edge = { id = 10, item = "stone-furnace", position = { x = 21, y = 11 } }
check(build.clear_footprint(edge, body, proto, edge.position, 0) == nil and edge._clear and edge._clear.entity == touching,
  "a tree whose box touches the footprint edge is mined before placement")

do
-- Item stacks lying on the footprint go into the main inventory as their own
-- stacks before placement: only what the inventory took leaves the ground,
-- and the rows name each stack's exact position.
local function lying(position, name, count)
  local rec = { name = name, count = count, quality = "normal" }
  local e = add({ type = "item-entity", name = "item-on-ground", position = position, force = neutral })
  e.stack = stacks.stack(function() return rec end, function(value) rec = value end, function() return e.valid end)
  e.destroy = function() e.valid = false end
  return e
end
reset()
local plates = lying({ x = 11.25, y = 10.6640625 }, "iron-plate", 3)
local beside = lying({ x = 14.5, y = 11 }, "coal", 2)
local ground_place = { id = 11, item = "stone-furnace", position = { x = 11, y = 11 } }
check(build.clear_footprint(ground_place, body, proto, ground_place.position, 0) == "ok" and not plates.valid
  and beside.valid and inventory["iron-plate"] == 3 and (inventory.coal or 0) == 0,
  "item stacks lying on the footprint are taken into the inventory; stacks beside it stay")
local rows = build.picked_up(ground_place, ground_place.position)
check(rows and #rows == 1 and rows[1].item == "iron-plate" and rows[1].count == 3 and rows[1].x == 11.25
  and rows[1].y == 10.6640625 and build.picked_up(ground_place, { x = 12, y = 11 }) == nil,
  "picked_up names each stack taken up with its exact position, for this footprint only")
local left_alone = lying({ x = 11.5, y = 11.5 }, "iron-plate", 2)
check(build.clear_footprint({ id = 12, position = { x = 11, y = 11 }, auto_clear = false }, body, proto, { x = 11, y = 11 }, 0) == "ok"
  and left_alone.valid and inventory["iron-plate"] == 3, "auto_clear=false leaves item stacks lying")
-- No room for a stack: it stays where it lies, whole, and the placement fails with a code.
local main = body.get_main_inventory
body.get_main_inventory = function() return stacks.view(inventory, function() return 1 end) end
local no_room = build.clear_footprint({ id = 13, position = { x = 11, y = 11 } }, body, proto, { x = 11, y = 11 }, 0)
check(type(no_room) == "table" and no_room.status == "failed" and no_room.outcome.code == "GROUND_ITEMS_NO_ROOM"
  and no_room.detail:match("item%-on%-ground iron%-plate x2 at %(11%.5, 11%.5%)") and left_alone.valid
  and left_alone.stack.count == 2 and inventory["iron-plate"] == 3,
  "a stack the inventory cannot take whole stays on the ground and the placement fails GROUND_ITEMS_NO_ROOM")
body.get_main_inventory = main
-- More stacks than one call takes: the rest follow on the next call, each call one clear.
reset()
for i = 1, 33 do lying({ x = 10.5 + (i % 3) * 0.25, y = 10.5 + (i % 4) * 0.25 }, "iron-plate", 1) end
local heap = { id = 14, item = "stone-furnace", position = { x = 11, y = 11 } }
check(build.clear_footprint(heap, body, proto, heap.position, 0) == nil and inventory["iron-plate"] == 32 and heap._clears == 1,
  "at most 32 stacks are taken up a call; the next call goes on")
check(build.clear_footprint(heap, body, proto, heap.position, 0) == "ok" and inventory["iron-plate"] == 33
  and #build.picked_up(heap, heap.position) == 33 and heap._clears == nil, "then the footprint is clear")
end

-- Embedded auto-supply runs once and reports.
reset()
local owner = { id = 9 }
local embedded
for _ = 1, 20 do
  embedded = supply.ensure(owner, { { name = "iron-plate", count = 1 } })
  if embedded then break end
end
check(embedded and embedded.status == "failed" and owner._supply == nil,
  "embedded supply reports a shortfall and clears itself")

-- insert_items auto-supply: the missing coal comes from a chest, then goes in.
reset()
package.loaded["scripts.actions.approach"] = { ensure = function() return "ok" end,
  ensure_entity = function() return "ok" end, find_entity_near = function(_, position) return at(position) end }
package.loaded["scripts.actions.transfer"] = nil -- build loaded it with the real approach
local transfer = require("scripts.actions.transfer")
supply.register_runner("extract", stub("extract", function(task)
  local source = at(task.target)
  for name, count in pairs(task.items) do move(source, name, count) end
  return { status = "done", detail = "took" }
end))
body.remove_item = function(stack) inventory[stack.name] = inventory[stack.name] - stack.count; return stack.count end
local fed = 0
local furnace = add({ type = "furnace", name = "stone-furnace", position = { x = 2.5, y = 0.5 }, items = { coal = 30 } })
furnace.get_output_inventory = function() return holder({}) end
furnace.insert = function(stack) fed = fed + stack.count; return stack.count end
chest({ x = 6.5, y = 0.5 }, { coal = 20 })
inventory.coal = 2
local refuel = { id = 11, target = { x = 2.5, y = 0.5 }, items = { coal = 5 } }
transfer.insert.start(refuel)
local inserted
for _ = 1, 10 do inserted = transfer.insert.tick(refuel); if inserted then break end end
check(inserted and inserted.status == "done" and fed == 5 and inventory.coal == 0 and calls[1].kind == "extract"
  and calls[1].task.target.x == 6.5 and calls[1].task.items.coal == 3,
  "insert fetches only the missing coal from an own chest, never from its target, then inserts")
local empty = { id = 12, target = { x = 2.5, y = 0.5 }, items = { coal = 50 } }
world[#world].items.coal = 0
transfer.insert.start(empty)
local zero
for _ = 1, 10 do zero = transfer.insert.tick(empty); if zero then break end end
check(zero and zero.status == "failed" and zero.detail:match("SUPPLY_SHORTFALL"), "an insert with nothing to fetch names the shortfall")

-- insert_items with several targets: each gets the same items, fetched in
-- one trip; a target that takes nothing is reported, the rest still filled.
reset()
local fed_by = {}
local function feedable(x, accepts)
  local f = add({ type = "furnace", name = "stone-furnace", position = { x = x, y = 0.5 }, items = {} })
  f.get_output_inventory = function() return holder({}) end
  f.insert = function(stack) if not accepts then return 0 end; fed_by[x] = (fed_by[x] or 0) + stack.count; return stack.count end
  return f
end
feedable(2.5, true); feedable(4.5, true); feedable(8.5, true); feedable(40.5, true)
chest({ x = 6.5, y = 1.5 }, { coal = 50 })
local several = { id = 13, targets = { { x = 2.5, y = 0.5 }, { x = 4.5, y = 0.5 }, { x = 8.5, y = 0.5 } }, items = { coal = 5 } }
local events_before = #((storage.factory_activity or {}).events or {})
transfer.insert.start(several)
local filled
for _ = 1, 20 do filled = transfer.insert.tick(several); if filled then break end end
check(filled and filled.status == "done" and filled.outcome.code == "INSERTED_ALL_TARGETS" and fed_by[2.5] == 5
  and fed_by[4.5] == 5 and fed_by[8.5] == 5 and #filled.outcome.targets == 3 and calls[1].kind == "extract"
  and calls[1].task.items.coal == 15 and #calls == 1,
  "insert_items fills several targets with the same items after one supply trip")
local fed_events = {}
for index = events_before + 1, #storage.factory_activity.events do
  local event = storage.factory_activity.events[index]
  if event.action == "insert" then fed_events[#fed_events + 1] = event.target.position.x end
end
check(#fed_events == 3 and fed_events[1] == 2.5 and fed_events[3] == 8.5,
  "each target's insert is recorded as a hand transfer into that machine")
reset()
fed_by = {}
feedable(2.5, true); feedable(4.5, false); feedable(9.5, true); feedable(40.5, true)
inventory.coal = 20
local named = { id = 14, targets = { name = "stone-furnace", near = { x = 3, y = 0.5 }, radius = 10 }, items = { coal = 5 } }
transfer.insert.start(named)
check(#named._targets == 3 and named._targets[1].x == 2.5 and named._targets[3].x == 9.5,
  "targets by name are own entities near a point, nearest first, within the radius")
local mixed
for _ = 1, 20 do mixed = transfer.insert.tick(named); if mixed then break end end
check(mixed and mixed.status == "partial" and mixed.outcome.code == "PARTIAL_INSERT_TARGETS"
  and fed_by[2.5] == 5 and fed_by[9.5] == 5 and fed_by[40.5] == nil and mixed.outcome.targets[2].status == "failed"
  and mixed.detail:match("1 of 3 targets"),
  "a target that takes nothing is named and the others are still filled")
check(not pcall(transfer.insert.start, { targets = { name = "stone-furnace", near = { x = 0, y = 0 }, radius = 64 }, items = { coal = 1 } })
  and not pcall(transfer.insert.start, { targets = {}, items = { coal = 1 } }),
  "a target search is bounded in radius and a target list is never empty")

local walk_state={phase="waiting",request_tick=123,requested_goal={x=4,y=5},target={x=4.5,y=5.5}}
local observed={target={x=30,y=40},_supply={_stack={{name="coal",count=10,phase="take",takes=1}},
  _sub={type="extract",target={x=4,y=5},_approach={walk=walk_state}}}}
local before_phase=walk_state.phase
local pending=supply.diagnostics(observed)
check(pending.stage=="auto_supply" and pending.target.x==30 and pending.supply.target.x==4
  and pending.supply.item=="coal" and pending.route.requested_goal.x==4
  and pending.route.resolved_goal.x==4.5 and walk_state.phase==before_phase,
  "readback separates nested stock-holder approach from final insertion target without advancing work")
check(owner._supply_result and owner._supply_result.status=="failed"
  and supply.diagnostics(owner).supply_result.status=="failed",
  "a completed embedded supply failure remains evidence after its nested owner is cleared")
observed._supply=nil;observed._supplied=true;observed._approach={walk=walk_state}
observed._supply_result={status="partial",code="SUPPLY_SHORTFALL"}
check(supply.diagnostics(observed).stage=="target"
  and supply.diagnostics(observed).supply_result.code=="SUPPLY_SHORTFALL",
  "final target approach retains the actual earlier supply result without implying insertion")
local cycle={phase="following"};cycle.walker=cycle
observed._approach={walk=cycle}
check(supply.diagnostics(observed).route.phase=="following",
  "readback terminates on a cyclic nested walker without advancing or scanning native state")

-- The dry-run bill: arithmetic over carried items, registry stock and own
-- line rates, one pool for every row; nothing moves and nothing is reserved.
reset()
crafting = {}
body.character_running_speed, body.character_crafting_speed_modifier = 0.15, 0
own_force.manual_crafting_speed_modifier = 0
recipes["iron-gear-wheel"].energy = 0.5
chest({ x = 30, y = 40 }, { ["iron-plate"] = 6 })
chest({ x = 3, y = 4 }, { ["iron-plate"] = 2 })
inventory["iron-gear-wheel"] = 1
local line_rates = autonomy.producing
autonomy.producing = function(item) if item == "iron-plate" then return 4, 1 end return 0, 0 end
local bill = supply.bill(body, { { name = "iron-gear-wheel", count = 10 }, { name = "iron-plate", count = 12 },
  { name = "stone", count = 3 }, { name = "uranium-ore", count = 2 } })
autonomy.producing = line_rates
local by_item = {}
for _, row in ipairs(bill) do by_item[row.item] = row end
local gear, plate, stone, uranium = by_item["iron-gear-wheel"], by_item["iron-plate"], by_item.stone, by_item["uranium-ore"]
check(#calls == 0 and #bill == 4 and inventory["iron-gear-wheel"] == 1, "the bill is a read: nothing moves")
check(plate.in_stock == 8 and plate.carried == 0 and plate.short == 4 and plate.made_per_min == 4
  and plate.minutes_at_rate == 1 and plate.needs_machine["iron-plate"] == 4 and plate.hand_craftable == nil,
  "a row gives in_stock, the short beyond carried and stock, own lines' rate and minutes at it; a smelted item needs a machine")
check(gear.carried == 1 and gear.in_stock == 0 and gear.short == 9 and gear.hand_craftable == 9 and gear.hand_craft_s == 4.5
  and gear.needs_machine["iron-plate"] == 18 and gear.made_per_min == nil and gear.minutes_at_rate == nil,
  "a hand-craftable short gives its craft seconds and the ingredients stock no longer covers (the plates went to their own row)")
check(stone.gatherable.stone == 3 and stone.needs_machine == nil and uranium.needs_machine["uranium-ore"] == 2
  and uranium.gatherable == nil, "nature's items are gatherable; one that needs a fluid to mine needs a machine")
check(plate.walk_s_lower_bound == 0.5 and gear.walk_s_lower_bound == nil and stone.walk_s_lower_bound == nil,
  "walk_s_lower_bound: straight line to the nearest holder at running speed, only for an item to fetch from stock")

-- queue_plan's warning: get_items with craft false beyond what is carried
-- and stocked (summed over such steps for the item) can only come off belts.
do
local warned = supply.take_only_warnings(body, {
  { action = "get_items", item = "iron-plate", count = 5, craft = false },
  { action = "get_items", item = "iron-plate", count = 5, craft = false },
  { action = "get_items", item = "iron-gear-wheel", count = 9 },
  { action = "walk_to", x = 0, y = 0 } })
check(#warned == 1 and warned[1].step == 2 and warned[1].code == "TAKE_ONLY_SHORT" and warned[1].asked == 10
  and warned[1].in_stock == 8 and warned[1].carried == 0 and warned[1].warning:find("craft true", 1, true) ~= nil,
  "a take-only fetch beyond carried and stocked counts is warned at its step; one that may hand-craft is not")
end
;(function()
  local old_reach = body.reach_distance
  body.reach_distance = 2
  local steps = {
    { item = "iron-plate", position = { x = 10, y = 0 }, _source = { index = 3 } },
    { item = "iron-plate", position = { x = 11, y = 0 } },
    { item = "stone", position = { x = 12, y = 0 } },
  }
  local state = supply.route_estimate_start(body, steps, bill)
  local budget = { left = 4 }
  check(supply.route_estimate_step(state, budget) == nil and state.cursor == 2 and budget.left == 0,
    "supply estimate yields after its work budget without scanning stock again")
  local estimate = supply.route_estimate_step(state, { left = 100 })
  check(#calls == 0 and estimate.steps[1].step == 1 and estimate.steps[1].layout_source.index == 3
    and estimate.steps[1].distance_tiles_lower_bound == 3
    and math.abs(estimate.steps[1].seconds_lower_bound - 1 / 3) < 0.00001,
    "the first stock use estimates straight-line travel less physical reach at current speed")
  check(estimate.steps[2].items[1].shared_initial_supply and estimate.steps[2].distance_tiles_lower_bound == 0,
    "repeated items share the initial fetch instead of counting an independent route twice")
  check(#estimate.steps[3].unavailable > 0 and estimate.steps[3].distance_tiles_lower_bound == 0,
    "unknown acquisition routes are explicit; a zero known bound does not claim zero actual travel")
  body.reach_distance = old_reach
end)()
local covered = supply.bill(body, { { name = "iron-gear-wheel", count = 1 } })[1]
check(covered.short == 0 and covered.hand_craftable == nil and covered.needs_machine == nil,
  "a carried item is no short")
autonomy.producing = function(item) if item == "iron-plate" then return 4, 1 end return 0, 0 end
local viewpoint = supply.bill({ valid = true, force = own_force, position = { x = 0, y = 0 } },
  { { name = "iron-plate", count = 3 } })[1]
autonomy.producing = line_rates
check(viewpoint.carried == 0 and viewpoint.in_stock == 8 and viewpoint.short == 0 and viewpoint.walk_s_lower_bound == nil,
  "a body-less viewpoint carries nothing and walks nowhere")
check(viewpoint.made_per_min == 4 and viewpoint.minutes_at_rate == nil,
  "a covered row still gives its own lines' rate, with no minutes for a short it has not")
check(supply.expected_minutes(9, 4) == 2.3 and supply.expected_minutes(1, 0) == nil,
  "expected_minutes rounds up to a tenth and needs a rate")

-- Enclosed by own entities: a nested walk ends BODY_ENCLOSED naming an own
-- blocker. The supply steps out through it once per frame (move_entity's
-- escape, a scripted runner here), starts the same action again, and only
-- when that is not possible ends pinned with BODY_ENCLOSED and the walk's
-- diagnostics, never a SUPPLY_SHORTFALL that tries every other source.
do
reset()
local boxed_in, escapes, escape_answer, released = true, {}, nil, {}
local ENCLOSED = { status = "failed", detail = "couldn't get in range: BODY_ENCLOSED: no path; enclosed by owned entities",
  outcome = { code = "BODY_ENCLOSED", diagnostics = { path = { start = { x = 0, y = 0 },
    suggested_recovery = { x = 1.5, y = 0.5, expected_name = "inserter" } } } } }
supply.register_runner("extract", stub("extract", function(task)
  if boxed_in then return ENCLOSED end
  local source = at(task.target)
  local n = 0
  for name, count in pairs(task.items) do n = n + move(source, name, count) end
  return { status = "done", detail = "took " .. n, outcome = { target = { name = source.name, type = source.type, position = source.position } } }
end))
supply.register_runner("move_entity", {
  start = function(task) escapes[#escapes + 1] = task end,
  tick = function(task)
    local answer = escape_answer(task)
    if answer.status == "done" then boxed_in = false end
    return answer
  end,
  cancelled = function(task) released[#released + 1] = task; return { code = "ESCAPE_CANCELLED", detail = "put it back" } end,
})
local STEPPED = { status = "done", detail = "stepped out through the inserter at (1.5, 0.5): took it up and put it back",
  outcome = { code = "ESCAPED" } }
escape_answer = function() return STEPPED end
chest({ x = 5.5, y = 0.5 }, { wood = 4 })
chest({ x = 9.5, y = 0.5 }, { wood = 40 })
local stepped = run({ items = { { name = "wood", count = 2 } } })
local extracts = {}
for _, call in ipairs(calls) do if call.kind == "extract" then extracts[#extracts + 1] = call.task end end
check(stepped.status == "done" and inventory.wood == 2 and #escapes == 1 and escapes[1].from.x == 1.5
  and escapes[1].to.x == 1.5 and escapes[1].through.x == 5.5 and escapes[1].through.y == 0.5
  and escapes[1].expected_name == "inserter" and #extracts == 2 and extracts[1].target.x == 5.5 and extracts[2].target.x == 5.5,
  "an enclosed fetch steps out through the named own blocker toward the source, then fetches from the same source again")
check(stepped.outcome.code == "SUPPLIED" and stepped.outcome.step_out.escaped
  and stepped.detail:match("stepped out through the inserter at %(1%.5, 0%.5%)"),
  "the supply's result says it stepped out")

-- The step-out fails: pinned at once, no other source walked to, and the
-- code is BODY_ENCLOSED with the walk's diagnostics and the step-out's error.
reset()
boxed_in, escapes = true, {}
escape_answer = function() return { status = "failed", detail = "ESCAPE_FAILED: took up the inserter at (1.5, 0.5),"
  .. " the walk out failed and it is back in place", outcome = { code = "ESCAPE_FAILED" } } end
chest({ x = 5.5, y = 0.5 }, { wood = 4 })
chest({ x = 9.5, y = 0.5 }, { wood = 40 })
local caged = run({ items = { { name = "wood", count = 2 } } })
extracts = {}
for _, call in ipairs(calls) do if call.kind == "extract" then extracts[#extracts + 1] = call.task end end
check(caged.status == "failed" and caged.outcome.code == "BODY_ENCLOSED" and #escapes == 1 and #extracts == 1
  and caged.outcome.diagnostics.path.suggested_recovery.expected_name == "inserter"
  and caged.outcome.step_out.attempted and caged.outcome.step_out.error:match("^ESCAPE_FAILED")
  and caged.detail:match("^BODY_ENCLOSED: missing 2 wood; stepping out failed: ESCAPE_FAILED")
  and not caged.detail:match("SUPPLY_SHORTFALL"),
  "a failed step-out pins the supply: BODY_ENCLOSED with the walk diagnostics, no other source tried")

-- Stepped out, but the fetch again ends enclosed: one step-out per frame.
reset()
boxed_in, escapes = true, {}
supply.register_runner("move_entity", {
  start = function(task) escapes[#escapes + 1] = task end,
  tick = function() return STEPPED end,
})
chest({ x = 5.5, y = 0.5 }, { wood = 4 })
local again = run({ items = { { name = "wood", count = 2 } } })
check(again.status == "failed" and again.outcome.code == "BODY_ENCLOSED" and #escapes == 1
  and again.outcome.step_out.escaped and again.detail:match("and the walk after it was still enclosed"),
  "a fetch still enclosed after its step-out ends BODY_ENCLOSED and steps out only once")

-- A plan that ends mid step-out lets go of the taken-up entity, from a
-- get_items step and through an action's embedded auto-supply.
reset()
boxed_in, escapes, released = true, {}, {}
supply.register_runner("move_entity", {
  start = function(task) escapes[#escapes + 1] = task end,
  tick = function() return nil end,
  cancelled = function(task) released[#released + 1] = task; return { code = "ESCAPE_CANCELLED", detail = "put it back" } end,
})
chest({ x = 5.5, y = 0.5 }, { wood = 4 })
local mid = { items = { { name = "wood", count = 2 } } }
supply.start(mid)
for _ = 1, 5 do supply.tick(mid) end
local note = supply.cancelled(mid)
local owner = { _supply = mid }
local owner_note = supply.cancel_nested(owner)
check(mid._escape and note and note.code == "ESCAPE_CANCELLED" and owner_note and owner_note.code == "ESCAPE_CANCELLED"
  and #released == 2 and released[1] == mid._escape and released[2] == mid._escape,
  "cancelling a supply mid step-out reaches the escape, directly and through an owner's _supply")
supply.register_runner("extract", stub("extract", function(task)
  local source = at(task.target)
  local transfers = {}
  for name, count in pairs(task.items) do transfers[#transfers + 1] = { item = name, extracted = move(source, name, count) } end
  return { status = "done", detail = "took", outcome = { transfers = transfers } }
end))
end
-- queue_plan's get_items checks are deliberate refusals (no source
-- location), so the RPC dispatcher answers them without counting a fault.
do
  local errors = require("scripts.errors")
  for _, step in ipairs({ { item = "iron-plate", count = 5001 }, { item = "iron-plate", count = 0 }, { count = 1 } }) do
    local ok, reason = pcall(supply.action.validate, step, 1)
    check(not ok and errors.deliberate(reason) and not tostring(reason):find(".lua:", 1, true),
      "get_items validation refuses deliberately: " .. tostring(reason))
  end
end

-- Hand-craft time is arithmetic the bots see, never advice: crafted_s (the
-- crafts a supply queued, in seconds at the body's crafting speed), the
-- get_items diagnostics, and craft = false, which skips hand-crafting and
-- ends with the shortfall and what hand-crafting it would take.
do
  local errors = require("scripts.errors")
  -- No remedy wording in any string a new fact carries.
  local REMEDY = { "should", "consider", "try ", "instead", "build ", "research ", "get_items it", "recommend" }
  local function facts_only(value, depth)
    depth = depth or 0
    if type(value) == "string" then
      for _, word in ipairs(REMEDY) do if value:lower():find(word, 1, true) then return false end end
      return true
    end
    if type(value) ~= "table" or depth > 6 then return true end
    for key, item in pairs(value) do
      if not facts_only(key, depth + 1) or not facts_only(item, depth + 1) then return false end
    end
    return true
  end
  reset()
  crafting = {}
  recipes["iron-gear-wheel"].energy = 0.5
  own_force.manual_crafting_speed_modifier, body.character_crafting_speed_modifier = 0.25, 0.25
  chest({ x = 5.5, y = 0.5 }, { ["iron-plate"] = 10 })
  local task = { items = { { name = "iron-gear-wheel", count = 5 } } }
  supply.start(task)
  local early = supply.diagnostics(task)
  check(early.stage == "get_items" and early.supply.item == "iron-gear-wheel" and early.supply.phase == "take"
    and early.supply.crafted_s == nil, "a get_items step's diagnostics show its own supply: phase and item")
  local result
  for _ = 1, 200 do result = supply.tick(task); if result then break end end
  check(result and result.status == "done" and result.outcome.crafted_s == 1.7
    and supply.diagnostics(task).supply.crafted_s == 1.7,
    "crafted_s: 5 gears at 0.5 s each and crafting speed 1.5 are 1.7 s, in the outcome and the diagnostics")
  check(facts_only(result.outcome) and facts_only(supply.diagnostics(task)), "crafted_s and diagnostics carry facts only")
  reset()
  local carried_only = run({ items = { { name = "iron-plate", count = 1 } } })
  check(carried_only.outcome.crafted_s == nil, "a supply that queued no crafts has no crafted_s")

  -- craft = false: plates are taken, nothing is hand-crafted, and the
  -- shortfall names the bill for the gears it did not craft.
  reset()
  crafting = {}
  chest({ x = 5.5, y = 0.5 }, { ["iron-plate"] = 4 })
  local off = run({ items = { { name = "iron-gear-wheel", count = 5 } }, craft = false })
  local crafted_calls = 0
  for _, call in ipairs(calls) do if call.kind == "craft" then crafted_calls = crafted_calls + 1 end end
  local row = off.outcome.hand_craft and off.outcome.hand_craft.items[1]
  check(off.status == "failed" and off.outcome.code == "SUPPLY_SHORTFALL" and crafted_calls == 0
    and next(crafting) == nil and (inventory["iron-gear-wheel"] or 0) == 0 and off.outcome.crafted_s == nil,
    "craft = false ends SUPPLY_SHORTFALL with nothing crafted and an empty crafting queue")
  check(off.outcome.missing[1].item == "iron-gear-wheel" and off.outcome.missing[1].missing == 5
    and off.outcome.shortfall[1].reason:find("not hand-crafted (craft is false)", 1, true),
    "the shortfall names the missing gears and that hand-crafting was off")
  check(row and row.item == "iron-gear-wheel" and row.hand_craftable == 5 and row.hand_craft_s == 1.7
    and off.outcome.hand_craft.total_s == 1.7 and #off.outcome.hand_craft.items == 1
    and row.needs_machine["iron-plate"] == 6,
    "craft = false reports the hand-craft bill: 5 gears in 1.7 s, plates beyond stock need a machine")
  check(facts_only(off.outcome) and facts_only(off.detail), "the craft = false shortfall carries facts only")
  reset()
  local still = run({ items = { { name = "iron-gear-wheel", count = 5 } } })
  check(still.status == "failed" and still.outcome.hand_craft == nil,
    "with crafting on (the default), a shortfall carries no hand-craft bill")
  own_force.manual_crafting_speed_modifier, body.character_crafting_speed_modifier = 0, 0

  local ok_off = pcall(supply.action.validate, { item = "iron-plate", count = 1, craft = false }, 1)
  local ok_bad, why = pcall(supply.action.validate, { item = "iron-plate", count = 1, craft = "no" }, 1)
  check(ok_off and not ok_bad and errors.deliberate(why) and tostring(why):find("craft must be true or false", 1, true)
    and supply.action.make_task({ item = "iron-plate", count = 1, craft = false }).craft == false,
    "get_items takes craft as a boolean and hands it to its task")
  check(supply.hand_craft(body, { { name = "iron-plate", count = 1 } }) == nil,
    "hand_craft is nil when nothing would be hand-crafted")
end

-- Holders the registry last read holding the item but empty now are passed
-- over a few at a time until one holds it; an empty take is not one of the
-- six takes; the take cap names the holders it left.
;(function()
  local registry_mock = package.loaded["scripts.registry"]
  local live_holders = registry_mock.holders_with
  -- The registry's last read: a chest's `seen` items when set, else its live ones.
  registry_mock.holders_with = function(item, position, cap, skip)
    local rows = {}
    for _, e in ipairs(world) do
      local seen = e.seen or e.items
      -- A destroyed chest stays listed until the registry's next read (gone).
      if (e.valid or e.gone) and e.type == "container" and (seen[item] or 0) > 0 then
        local row = { entity = e, type = e.type, position = e.position }
        if not skip(row) then rows[#rows + 1] = row end
      end
    end
    table.sort(rows, function(a, b) return a.position.x < b.position.x end)
    while #rows > cap do table.remove(rows) end
    return rows
  end
  supply.register_runner("extract", stub("extract", function(task)
    local source = at(task.target)
    if source.vanish then source.items = {} end
    for name, count in pairs(task.items) do move(source, name, count) end
    return { status = "done", detail = "took" }
  end))
  prototypes.item["steel-plate"] = prototypes.item["steel-plate"] or { stack_size = 100 }

  reset()
  for x = 2, 6 do chest({ x = x + 0.5, y = 0.5 }, {}).seen = { ["steel-plate"] = 10 } end
  local far = chest({ x = 20.5, y = 0.5 }, { ["steel-plate"] = 50 })
  local stale = run({ items = { { name = "steel-plate", count = 10 } } })
  check(stale.status == "done" and #calls == 1 and calls[1].task.target.x == 20.5 and far.items["steel-plate"] == 40,
    "holders the registry last saw holding the item but empty now are passed over until one holds it")

  reset()
  for x = 2, 6 do
    local gone = chest({ x = x + 0.5, y = 0.5 }, {})
    gone.seen, gone.gone, gone.valid = { ["steel-plate"] = 10 }, true, false
  end
  local beyond = chest({ x = 20.5, y = 0.5 }, { ["steel-plate"] = 50 })
  local gone_run = run({ items = { { name = "steel-plate", count = 10 } } })
  check(gone_run.status == "done" and #calls == 1 and calls[1].task.target.x == 20.5 and beyond.items["steel-plate"] == 40,
    "registry holders whose chest is gone are passed over too, so the scan reaches one that holds it")

  reset()
  for x = 2, 4 do chest({ x = x + 0.5, y = 0.5 }, { ["steel-plate"] = 5 }).vanish = true end
  for x = 5, 9 do chest({ x = x + 0.5, y = 0.5 }, { ["steel-plate"] = 1 }) end
  chest({ x = 20.5, y = 0.5 }, { ["steel-plate"] = 50 })
  local emptied = run({ items = { { name = "steel-plate", count = 10 } } })
  check(emptied.status == "done" and #calls == 9 and calls[9].task.target.x == 20.5 and inventory["steel-plate"] == 10,
    "takes that found their source empty are not among the six: three empty and six real takes fill the need")
  reset()
  for x = 2, 7 do chest({ x = x + 0.5, y = 0.5 }, { ["steel-plate"] = 5 }).vanish = true end
  chest({ x = 20.5, y = 0.5 }, { ["steel-plate"] = 50 })
  local walked_empty = run({ items = { { name = "steel-plate", count = 10 } } })
  check(walked_empty.status == "failed" and #calls == 6
    and walked_empty.detail:find("6 more were empty); untried: chest at (20.5, 0.5) holds 50", 1, true) ~= nil,
    "empty takes are bounded too (six), and the holders left are named")

  reset()
  for x = 2, 9 do chest({ x = x + 0.5, y = 0.5 }, { ["steel-plate"] = 1 }) end
  local capped = run({ items = { { name = "steel-plate", count = 8 } } })
  local row = capped.outcome.shortfall[1]
  check(capped.status == "partial" and #calls == 6 and inventory["steel-plate"] == 6 and row.untried_holders
    and #row.untried_holders == 2 and row.untried_holders[1].x == 8.5 and row.untried_holders[1].count == 1
    and row.untried_holders[1].kind == "chest"
    and capped.detail:find("took from 6 sources (at most 6 per item; 0 more were empty); untried: chest at (8.5, 0.5) holds 1", 1, true),
    "the take cap ends the search and the shortfall lists the holders it did not try, with position and count")
  registry_mock.holders_with = live_holders
end)()

-- Smelting passes over a furnace an own inserter or loader serves (a
-- line's, even while starved and idle), and the shortfall names each
-- furnace passed over and why.
;(function()
  local function idle_furnace_at(x, unit)
    local f = add({ type = "furnace", name = "stone-furnace", position = { x = x, y = 0 }, items = {}, unit_number = unit,
      bounding_box = { left_top = { x = x - 1, y = -1 }, right_bottom = { x = x + 1, y = 1 } },
      prototype = { crafting_categories = { smelting = true }, get_crafting_speed = function() return 2 end } })
    f.source = {}
    f.get_inventory = function(id)
      local book = id == defines.inventory.furnace_source and f.source or f.items
      return { get_item_count = function(name)
        if name then return book[name] or 0 end
        local total = 0; for _, n in pairs(book) do total = total + n end; return total
      end }
    end
    f.get_output_inventory = function() return holder(f.items) end
    f.get_fuel_inventory = function() return { is_empty = function() return false end } end
    f.is_crafting = function() return false end
    return f
  end
  supply.register_runner("extract", stub("extract", function(task)
    local source = at(task.target)
    for name, count in pairs(task.items) do move(source, name, count) end
    return { status = "done", detail = "took" }
  end))
  -- The body's load smelts at once here.
  supply.register_runner("insert", stub("insert", function(task)
    local f = at(task.target)
    for name, count in pairs(task.items) do
      inventory[name] = inventory[name] - count
      if name == "iron-ore" then f.items["iron-plate"] = (f.items["iron-plate"] or 0) + count end
    end
    return { status = "done", detail = "inserted", outcome = { transfers = {} } }
  end))
  local function served_queries(from)
    local n = 0
    for index = from + 1, #queries do
      local q = queries[index]
      if type(q.type) == "table" and q.type[1] == "inserter" then
        n = n + 1
        if not (q.limit <= 24 and q.radius < 6 and q.position) then n = n + 100 end
      end
    end
    return n
  end

  reset()
  chest({ x = 1.5, y = 3.5 }, { ["iron-ore"] = 20 })
  local line = idle_furnace_at(4, 51)
  add({ type = "inserter", name = "inserter", position = { x = 4.5, y = 1.5 }, drop_target = line })
  local free = idle_furnace_at(9, 52)
  local smelted = run({ items = { { name = "iron-plate", count = 5 } } })
  local load
  for _, call in ipairs(calls) do if call.kind == "insert" then load = call end end
  check(smelted.status == "done" and load and load.task.target.x == 9 and free.items["iron-plate"] == 0
    and (line.items["iron-plate"] or 0) == 0,
    "supply smelting passes over an idle furnace an own inserter feeds and loads the free one")
  local checked = served_queries(0)
  check(checked >= 1 and checked <= 2, "each furnace is checked once, by one bounded query around it (" .. checked .. ")")

  reset()
  chest({ x = 1.5, y = 3.5 }, { ["iron-ore"] = 20 })
  local fed_line = idle_furnace_at(4, 53)
  add({ type = "inserter", name = "long-handed-inserter", position = { x = 4.5, y = -2.5 }, pickup_target = fed_line })
  local loaded = idle_furnace_at(9, 54)
  add({ type = "loader-1x1", name = "loader-1x1", position = { x = 10.5, y = 0.5 }, loader_container = loaded })
  local refused = run({ items = { { name = "iron-plate", count = 5 } } })
  local rejected = refused.outcome.shortfall[1].rejected_furnaces
  check(refused.status == "failed" and rejected and #rejected == 2 and rejected[1].x == 4
    and rejected[1].reason == "an own long-handed-inserter at (4.5, -2.5) feeds or empties it"
    and rejected[2].reason:find("loader%-1x1") ~= nil
    and refused.detail:find("passed over stone-furnace at (4.0, 0.0): an own long-handed-inserter", 1, true) ~= nil,
    "with every furnace served, the shortfall names each furnace passed over and the inserter or loader serving it")

  -- More furnaces than one tick checks: the search resumes next tick.
  reset()
  chest({ x = 1.5, y = 3.5 }, { ["iron-ore"] = 20 })
  for i = 1, 10 do
    local f = idle_furnace_at(2 + 3 * i, 60 + i)
    add({ type = "inserter", name = "inserter", position = { x = 2 + 3 * i, y = 1.5 }, drop_target = f })
  end
  local far_free = idle_furnace_at(50, 99)
  local spread = { items = { { name = "iron-plate", count = 5 } } }
  supply.start(spread)
  local most, result = 0, nil
  for _ = 1, 400 do
    local before = #queries
    result = supply.tick(spread)
    most = math.max(most, served_queries(before))
    if result then break end
  end
  check(result and result.status == "done" and far_free.items["iron-plate"] == 0 and most <= 8,
    "eleven candidate furnaces are checked at most eight a tick (" .. most .. ")")

  -- The dry run's smelt estimate counts no served furnace.
  reset()
  chest({ x = 1.5, y = 3.5 }, { ["iron-ore"] = 20 })
  local only = idle_furnace_at(4, 70)
  local feeder = add({ type = "inserter", name = "inserter", position = { x = 4.5, y = 1.5 }, drop_target = only })
  local rows = supply.unobtainable(body, { { name = "iron-plate", count = 5 } })
  check(#rows == 1 and rows[1].reason:find("no idle own furnace smelts it (smelting; one an own inserter or loader serves is a line's)", 1, true) ~= nil,
    "the dry run counts no idle furnace an own inserter serves")
  feeder.valid = false
  check(#supply.unobtainable(body, { { name = "iron-plate", count = 5 } }) == 0,
    "an idle furnace no inserter serves smelts the dry run's plates")

  -- An insert whose fetch ended on a full body says so in its outcome.
  reset()
  local main = body.get_main_inventory
  body.get_main_inventory = function()
    return { get_insertable_count = function() return 0 end, count_empty_stacks = function() return 0 end,
      get_item_count = function(name) return inventory[name] or 0 end, get_contents = function() return {} end }
  end
  local target = add({ type = "furnace", name = "stone-furnace", position = { x = 2.5, y = 0.5 }, items = {} })
  target.get_output_inventory = function() return holder({}) end
  target.insert = function(stack) return stack.count end
  chest({ x = 6.5, y = 0.5 }, { coal = 20 })
  local full_insert = { id = 21, target = { x = 2.5, y = 0.5 }, items = { coal = 5 } }
  transfer.insert.start(full_insert)
  local outcome
  for _ = 1, 10 do outcome = transfer.insert.tick(full_insert); if outcome then break end end
  body.get_main_inventory = main
  check(outcome and outcome.status == "failed" and outcome.outcome.code == "ZERO_PROGRESS"
    and outcome.outcome.inventory_full == true and outcome.detail:find("inventory full", 1, true) ~= nil,
    "an insert a full body could not fetch for carries inventory_full")
end)()
os.exit(failures == 0 and 0 or 1)
