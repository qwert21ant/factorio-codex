-- map_render {area, surface?, layers?}: a text map of one charted area (at
-- most MAX_SIDE tiles a side), two characters a tile, with labelled axes and
-- a legend of only the glyphs it uses. A reading of what stands there, never
-- a judgement or a plan. layers (default {"entities"}) picks what it reads:
--   entities   the own entities (the glyphs below)
--   terrain    liquid tiles ~, cliffs %, trees t, rocks r (any other
--              natural simple entity too); terrain lists them as data
--   resources  every resource tile, also under a building: a letter by
--              resource and its amount level 1-4 (LEVELS); resources lists
--              each resource's tiles, total and exact amounts in row runs
-- A cell shows one glyph: an entity first, then a cliff, a resource, a
-- rock, a tree, a liquid tile, else empty. What a glyph hides stays in the
-- data: resources and terrain count the tiles an entity covers (covered).
--
--   belts            > < ^ v along their direction
--   underground      i (entrance) or o (exit) and its direction
--   splitter         S and its direction on both of its tiles
--   loader           l and its direction
--   inserters        a letter by kind (b burner, n inserter, L long-handed,
--                    f fast, u bulk, s stack, n any other) and the way it
--                    moves items: from its pickup to its drop position
--   poles            p small, P medium, B big, Q substation, e any other
--   chests           C container, c logistic container
--   pipes, walls     =, # (a pipe-to-ground = and its direction)
--   machines         a letter by type over its whole footprint and its
--                    number mod 10 (machines lists each: glyph, name,
--                    position, recipe)
--   ghosts           g
--   unknown          ? (and a digit when it covers more than one tile)
--   empty            .
-- A cell is the tile from (x, y) to (x + 1, y + 1); the axes name tiles.
-- Entities reaching in from outside the area are drawn where they cover it,
-- when their own chunk is charted. Cost: one bounded area query, about
-- PER_ENTITY work items an entity and PER_ROW a row, PER_NATURAL a
-- resource, tree, rock or cliff and PER_TILE a liquid tile (one area query a
-- layer), over ticks as a job.
local surfaces = require("scripts.surfaces")
local blueprints = require("scripts.blueprints")

local M = {}

M.MAX_SIDE = 64
M.MAX_MACHINES = 96
M.PER_ENTITY = 2
M.PER_ROW = 2
M.PER_NATURAL = 1
M.PER_TILE = 1
M.MAX_CLIFFS = 64 -- cliff positions terrain lists; the rest are counted
M.LAYERS = { entities = true, terrain = true, resources = true }
-- Amount levels of a resource tile: a finite resource by its amount, an
-- infinite one (crude oil) by its yield, amount / normal amount in percent.
M.LEVELS = { finite = { 1000, 5000, 20000 }, infinite = { 50, 100, 200 } }
-- Resource letters: a fixed one for known resources, else the next free
-- one of POOL (letters no other glyph uses).
local RESOURCE_LETTER = { ["iron-ore"] = "j", ["copper-ore"] = "d", coal = "k", stone = "y", ["uranium-ore"] = "z",
  ["crude-oil"] = "w", ["tungsten-ore"] = "m", calcite = "a", scrap = "x" }
local POOL = "adjkmqwxyz"
local NATURAL = { cliff = "% ", tree = "t ", rock = "r ", liquid = "~ " }
local AREA_TILES_PER_WORK = 64
local LABEL_WIDTH = 7

local ARROW = { [0] = "^", [4] = ">", [8] = "v", [12] = "<" }
local function arrow(direction) return ARROW[direction] or "?" end

local BELTS = { ["transport-belt"] = true }
local INSERTER_LETTER = { ["burner-inserter"] = "b", inserter = "n", ["long-handed-inserter"] = "L",
  ["fast-inserter"] = "f", ["bulk-inserter"] = "u", ["stack-inserter"] = "s" }
local POLE_LETTER = { ["small-electric-pole"] = "p", ["medium-electric-pole"] = "P", ["big-electric-pole"] = "B",
  substation = "Q" }
local MACHINE_LETTER = { furnace = "F", ["assembling-machine"] = "A", ["mining-drill"] = "D", lab = "R",
  boiler = "K", generator = "G", ["offshore-pump"] = "O", pump = "O", ["storage-tank"] = "T",
  ["solar-panel"] = "E", accumulator = "M", ["rocket-silo"] = "Z", beacon = "Y", roboport = "H", radar = "V",
  reactor = "N", ["heat-pipe"] = "h", ["agricultural-tower"] = "J", ["cargo-landing-pad"] = "X",
  ["fusion-reactor"] = "N", ["fusion-generator"] = "G", ["lightning-attractor"] = "I",
  ["asteroid-collector"] = "W", thruster = "W" }

-- What each glyph's first character means (a machine letter: its type).
local MEANING = {
  [">"] = "belt moving east", ["<"] = "belt moving west", ["^"] = "belt moving north", ["v"] = "belt moving south",
  i = "underground belt entrance (then its direction)", o = "underground belt exit (then its direction)",
  S = "splitter (then its direction), on both of its tiles", l = "loader (then its direction)",
  b = "burner inserter", n = "inserter", L = "long-handed inserter", f = "fast inserter", u = "bulk inserter",
  s = "stack inserter",
  p = "small electric pole", P = "medium electric pole", B = "big electric pole", Q = "substation",
  e = "electric pole", C = "chest", c = "logistic chest", ["="] = "pipe (pipe-to-ground: then its direction)",
  ["#"] = "wall or gate", g = "ghost (not built yet)", ["?"] = "other", ["."] = "empty",
  ["~"] = "liquid tile", ["%"] = "cliff", t = "tree", r = "rock or other natural obstacle",
}
local INSERTER_NOTE = "; the arrow is where it moves items: from its pickup side to its drop side"

local function read(fn)
  local ok, value = pcall(fn)
  if ok then return value end
end

local function round1(v) return math.floor(v * 10 + 0.5) / 10 end

-- The way an inserter moves items, as an arrow from pickup to drop.
local function flow_arrow(e)
  local pickup = read(function() return e.pickup_position end)
  local drop = read(function() return e.drop_position end)
  if not (pickup and drop) then return arrow(e.direction) end
  local dx, dy = drop.x - pickup.x, drop.y - pickup.y
  if math.abs(dx) >= math.abs(dy) then return dx >= 0 and ">" or "<" end
  return dy >= 0 and "v" or "^"
end

-- The glyph of an entity and whether it is a machine (numbered).
local function glyph_of(e)
  local kind, name = e.type, e.name
  if kind == "entity-ghost" then return "g ", false end
  if BELTS[kind] then return arrow(e.direction) .. " ", false end
  if kind == "underground-belt" then
    local end_type = read(function() return e.belt_to_ground_type end)
    return (end_type == "output" and "o" or "i") .. arrow(e.direction), false
  end
  if kind == "splitter" or kind == "lane-splitter" then return "S" .. arrow(e.direction), false end
  if kind == "loader" or kind == "loader-1x1" then return "l" .. arrow(e.direction), false end
  if kind == "inserter" then return (INSERTER_LETTER[name] or "n") .. flow_arrow(e), false end
  if kind == "electric-pole" then return (POLE_LETTER[name] or "e") .. " ", false end
  if kind == "container" then return "C ", false end
  if kind == "logistic-container" then return "c ", false end
  if kind == "pipe" then return "= ", false end
  if kind == "pipe-to-ground" then return "=" .. arrow(e.direction), false end
  if kind == "wall" or kind == "gate" then return "# ", false end
  local letter = MACHINE_LETTER[kind]
  if letter then return letter, true end
  return "?", nil
end

-- The tiles an entity covers: x0, y0, x1, y1.
local function tiles(e)
  local box = e.bounding_box
  return math.floor(box.left_top.x + 0.01), math.floor(box.left_top.y + 0.01),
    math.floor(box.right_bottom.x - 0.01), math.floor(box.right_bottom.y - 0.01)
end

local function layers_of(value)
  if value == nil then return { entities = true } end
  if type(value) ~= "table" or #value == 0 then
    error("map_render layers must be a non-empty list of entities, terrain, resources", 0)
  end
  local out = {}
  for _, name in ipairs(value) do
    if not M.LAYERS[name] then
      error("map_render layer " .. tostring(name) .. " is not one of entities, terrain, resources", 0)
    end
    out[name] = true
  end
  return out
end

local function start(params)
  params = type(params) == "table" and params or {}
  if params.area == nil then error("map_render needs area {left_top, right_bottom}", 0) end
  local layers = layers_of(params.layers)
  local target = surfaces.target(params.surface)
  local c = { surface = target.surface, force = target.force }
  local platform = surfaces.is_platform(target.surface)
  local area = blueprints.area(c, params, "map_render", platform)
  local x0, y0 = math.floor(area.left_top.x), math.floor(area.left_top.y)
  local x1 = math.min(math.ceil(area.right_bottom.x), x0 + M.MAX_SIDE)
  local y1 = math.min(math.ceil(area.right_bottom.y), y0 + M.MAX_SIDE)
  return { surface_index = target.surface.index, surface = target.ref, first_tick = game.tick, platform = platform,
    x0 = x0, y0 = y0, x1 = x1, y1 = y1, grid = {}, legend = {}, machines = {}, omitted_machines = 0, numbered = 0,
    hidden = 0, next = 1, row = y0, lines = {}, layers = layers,
    -- The terrain and resource layers: what lies under each cell.
    natural = {}, res_top = {}, res_cells = {}, res_names = {}, res_letters = {}, liquid = {}, liquid_names = {},
    cliffs = {}, cliff_count = 0, trees = 0, rocks = 0, natural_next = 1, res_next = 1, tile_next = 1 }
end

-- Notes a glyph's meaning and names for the legend.
local function note(state, key, meaning, name)
  local entry = state.legend[key]
  if not entry then entry = { meaning = meaning, names = {} }; state.legend[key] = entry end
  entry.names[name] = true
end

local function meaning_of(e, glyph, machine, multi)
  if machine then return e.type .. " (the digit is its number mod 10, see machines)" end
  if machine == nil then
    return multi and "other, over its footprint (the digit is its number mod 10, see machines)" or MEANING["?"]
  end
  local text = MEANING[glyph:sub(1, 1)] or MEANING["?"]
  if e.type == "inserter" then text = text .. INSERTER_NOTE end
  return text
end

local function place(state, e)
  local glyph, machine = glyph_of(e)
  local x0, y0, x1, y1 = tiles(e)
  local multi = x1 > x0 or y1 > y0
  local meaning = meaning_of(e, glyph, machine, multi)
  local key = glyph
  if machine or (machine == nil and multi) then
    state.numbered = state.numbered + 1
    key = glyph .. "#"
    glyph = glyph .. tostring(state.numbered % 10)
    if #state.machines < M.MAX_MACHINES then
      local row = { glyph = glyph, name = e.name, position = { x = round1(e.position.x), y = round1(e.position.y) } }
      local recipe = read(function() local r = e.get_recipe(); return r and r.name end)
      if recipe then row.recipe = recipe end
      state.machines[#state.machines + 1] = row
    else
      state.omitted_machines = state.omitted_machines + 1
    end
  elseif machine == nil then
    glyph, key = "? ", "? "
  end
  -- Two types sharing a machine letter keep apart in the legend.
  if machine then key = key .. " " .. e.type end
  note(state, key, meaning, e.type == "entity-ghost" and (read(function() return e.ghost_name end) or e.name) or e.name)
  for y = math.max(y0, state.y0), math.min(y1, state.y1 - 1) do
    local row = state.grid[y]
    if not row then row = {}; state.grid[y] = row end
    for x = math.max(x0, state.x0), math.min(x1, state.x1 - 1) do row[x] = glyph end
  end
end

local function axis(state)
  local width = state.x1 - state.x0
  local top = {}
  local units = {}
  for i = 1, LABEL_WIDTH + 2 * width do top[i] = " " end
  local free = LABEL_WIDTH + 1
  for x = state.x0, state.x1 - 1 do
    local column = LABEL_WIDTH + 2 * (x - state.x0) + 1
    if (x % 10 == 0 or x == state.x0) and column >= free then
      local label = tostring(x)
      for k = 1, #label do top[column + k - 1] = label:sub(k, k) end
      free = column + #label + 1
    end
    units[#units + 1] = tostring(math.abs(x) % 10) .. " "
  end
  local x_label = "x"
  for k = 1, #x_label do top[k] = x_label:sub(k, k) end
  return (table.concat(top):gsub("%s+$", "")), string.rep(" ", LABEL_WIDTH - 2) .. "y " .. table.concat(units)
end

-- The legend: glyph -> "meaning: names" (a machine letter with "#" for
-- its digit and its type when two types share the letter).
local function legend_rows(state)
  local out, keys = {}, {}
  for key in pairs(state.legend) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local entry = state.legend[key]
    local names = {}
    for name in pairs(entry.names) do names[#names + 1] = name end
    table.sort(names)
    local glyph = key:match("^(%S#)") or key
    if out[glyph] then glyph = key end
    out[glyph] = entry.meaning .. ": " .. table.concat(names, ", ")
  end
  return out
end

-- The resource letter of a name, kept for the whole map.
local function resource_letter(state, name)
  local letter = state.res_letters[name]
  if letter then return letter end
  local used = {}
  for _, other in pairs(state.res_letters) do used[other] = true end
  letter = RESOURCE_LETTER[name]
  if not letter or used[letter] then
    -- A free letter no known resource prefers, else any free one.
    local reserved = {}
    for _, preferred in pairs(RESOURCE_LETTER) do reserved[preferred] = true end
    letter = "$"
    for pass = 1, 2 do
      for i = 1, #POOL do
        local candidate = POOL:sub(i, i)
        if letter == "$" and not used[candidate] and (pass == 2 or not reserved[candidate]) then letter = candidate end
      end
    end
  end
  state.res_letters[name] = letter
  return letter
end

-- A resource tile's amount level, 1-4 (LEVELS).
local function level_of(row, amount)
  local bounds, value = M.LEVELS.finite, amount
  if row.infinite then
    bounds = M.LEVELS.infinite
    value = row.normal and row.normal > 0 and amount / row.normal * 100 or 0
  end
  for i, bound in ipairs(bounds) do if value < bound then return i end end
  return #bounds + 1
end

local function level_text(row)
  local b = row.infinite and M.LEVELS.infinite or M.LEVELS.finite
  if row.infinite then
    return string.format("1 under %d%%, 2 under %d%%, 3 under %d%%, 4 from %d%% yield", b[1], b[2], b[3], b[3])
  end
  return string.format("1 under %d, 2 under %d, 3 under %d, 4 from %d", b[1], b[2], b[3], b[3])
end

local function resource_row(state, e)
  local name = e.name
  local row = state.res_names[name]
  if row then return row end
  row = { name = name, glyph = resource_letter(state, name), tiles = 0, amount = 0, covered = 0, runs = {} }
  local proto = read(function() return e.prototype end)
  if proto and read(function() return proto.infinite_resource end) == true then
    row.infinite = true
    row.normal = read(function() return proto.normal_resource_amount end)
  end
  state.res_names[name] = row
  return row
end

local function cell_of(grid, y)
  local row = grid[y]
  if not row then row = {}; grid[y] = row end
  return row
end

-- A natural entity (tree, rock, cliff) over the tiles its box covers.
local function place_natural(state, e)
  local kind = e.type == "simple-entity" and "rock" or e.type
  if kind == "cliff" then
    state.cliff_count = state.cliff_count + 1
    if #state.cliffs < M.MAX_CLIFFS then state.cliffs[#state.cliffs + 1] = { x = round1(e.position.x), y = round1(e.position.y) } end
  elseif kind == "tree" then state.trees = state.trees + 1
  else state.rocks = state.rocks + 1 end
  note(state, NATURAL[kind], MEANING[NATURAL[kind]:sub(1, 1)], e.name)
  local rank = kind == "cliff" and 3 or kind == "rock" and 2 or 1
  local x0, y0, x1, y1 = tiles(e)
  for y = math.max(y0, state.y0), math.min(y1, state.y1 - 1) do
    local row = cell_of(state.natural, y)
    for x = math.max(x0, state.x0), math.min(x1, state.x1 - 1) do
      if not row[x] or row[x] < rank then row[x] = rank end
    end
  end
end

-- One area query of the given filter, charged like the entity query.
local function query(state, c, budget, filter)
  filter.area = { left_top = { x = state.x0, y = state.y0 }, right_bottom = { x = state.x1, y = state.y1 } }
  local tiles_n = (state.x1 - state.x0) * (state.y1 - state.y0)
  budget.left = budget.left - 3 * math.ceil(tiles_n / AREA_TILES_PER_WORK)
  return filter.tiles and c.surface.find_tiles_filtered({ area = filter.area, collision_mask = "water_tile" })
    or c.surface.find_entities_filtered(filter)
end

-- The terrain and resource layers, a query and then an item at a time;
-- true once read.
local function read_layers(state, c, budget)
  if state.layers.resources then
    if not state.res_found then
      if budget.left <= 0 then return false end
      state.res_found = query(state, c, budget, { type = "resource" })
    end
    while state.res_next <= #state.res_found do
      if budget.left <= 0 then return false end
      local e = state.res_found[state.res_next]
      state.res_next, budget.left = state.res_next + 1, budget.left - M.PER_NATURAL
      local amount = e.valid and read(function() return e.amount end)
      if amount then
        local x, y = math.floor(e.position.x), math.floor(e.position.y)
        if x >= state.x0 and x < state.x1 and y >= state.y0 and y < state.y1 then
          local row = resource_row(state, e)
          row.tiles, row.amount = row.tiles + 1, row.amount + amount
          local cells = cell_of(state.res_cells, y)
          cells[x] = cells[x] or {}
          cells[x][#cells[x] + 1] = { row = row, amount = amount }
          local top = cell_of(state.res_top, y)
          if not top[x] or top[x].amount < amount then top[x] = { row = row, amount = amount } end
        end
      end
    end
  end
  if state.layers.terrain then
    if not state.natural_found then
      if budget.left <= 0 then return false end
      state.natural_found = query(state, c, budget, { type = { "tree", "simple-entity", "cliff" } })
    end
    while state.natural_next <= #state.natural_found do
      if budget.left <= 0 then return false end
      local e = state.natural_found[state.natural_next]
      state.natural_next, budget.left = state.natural_next + 1, budget.left - M.PER_NATURAL
      if e.valid then
        local p = e.position
        local inside = p.x >= state.x0 and p.x <= state.x1 and p.y >= state.y0 and p.y <= state.y1
        if inside or surfaces.charted(c.force, c.surface, math.floor(p.x / 32), math.floor(p.y / 32), state.platform) then
          place_natural(state, e)
        else
          state.hidden = state.hidden + 1
        end
      end
    end
    if not state.tiles_found then
      if budget.left <= 0 then return false end
      state.tiles_found = query(state, c, budget, { tiles = true })
    end
    while state.tile_next <= #state.tiles_found do
      if budget.left <= 0 then return false end
      local tile = state.tiles_found[state.tile_next]
      state.tile_next, budget.left = state.tile_next + 1, budget.left - M.PER_TILE
      local p = read(function() return tile.position end)
      if p then
        cell_of(state.liquid, p.y)[p.x] = true
        local name = read(function() return tile.name end) or "?"
        state.liquid_names[name] = (state.liquid_names[name] or 0) + 1
        note(state, NATURAL.liquid, MEANING["~"], name)
      end
    end
  end
  return true
end

-- The glyph of a cell with no entity: cliff, resource, rock, tree, liquid.
local function under_glyph(state, x, y)
  local natural = state.natural[y] and state.natural[y][x]
  if natural == 3 then return NATURAL.cliff end
  local top = state.res_top[y] and state.res_top[y][x]
  if top then return top.row.glyph .. tostring(level_of(top.row, top.amount)) end
  if natural == 2 then return NATURAL.rock end
  if natural == 1 then return NATURAL.tree end
  if state.liquid[y] and state.liquid[y][x] then return NATURAL.liquid end
end

-- The data of one row: resource amounts and liquid tiles in runs, and the
-- tiles an entity covers.
local function row_data(state, y, row)
  local cells = state.res_cells[y]
  if cells then
    local open = {}
    for x = state.x0, state.x1 - 1 do
      local here = cells[x]
      local seen = {}
      for _, cell in ipairs(here or {}) do
        local r = cell.row
        seen[r] = true
        if row[x] then r.covered = r.covered + 1 end
        local run = open[r]
        if run and run.x + #run.amounts == x then
          run.amounts[#run.amounts + 1] = cell.amount
        else
          run = { x = x, y = y, amounts = { cell.amount } }
          r.runs[#r.runs + 1] = run
          open[r] = run
        end
      end
      for r in pairs(open) do if not seen[r] then open[r] = nil end end
    end
  end
  local liquid = state.liquid[y]
  if liquid then
    local run
    for x = state.x0, state.x1 - 1 do
      if liquid[x] then
        if row[x] then state.liquid_covered = (state.liquid_covered or 0) + 1 end
        if run and run.x + run.length == x then run.length = run.length + 1
        else
          run = { x = x, y = y, length = 1 }
          state.liquid_runs = state.liquid_runs or {}
          state.liquid_runs[#state.liquid_runs + 1] = run
        end
      end
    end
  end
end

local function step(state, budget)
  local c = surfaces.job_context(state)
  if not state.found then
    if budget.left <= 0 then return nil end
    if state.layers.entities then
      local area = { left_top = { x = state.x0, y = state.y0 }, right_bottom = { x = state.x1, y = state.y1 } }
      state.found = c.surface.find_entities_filtered({ area = area, force = c.force })
      local tiles_n = (state.x1 - state.x0) * (state.y1 - state.y0)
      budget.left = budget.left - 3 * math.ceil(tiles_n / AREA_TILES_PER_WORK)
    else
      state.found = {}
    end
  end
  while state.next <= #state.found do
    if budget.left <= 0 then return nil end
    local e = state.found[state.next]
    state.next, budget.left = state.next + 1, budget.left - M.PER_ENTITY
    if e.valid and e.type ~= "character" then
      local p = e.position
      local inside = p.x >= state.x0 and p.x <= state.x1 and p.y >= state.y0 and p.y <= state.y1
      if inside or surfaces.charted(c.force, c.surface, math.floor(p.x / 32), math.floor(p.y / 32), state.platform) then
        place(state, e)
      else
        state.hidden = state.hidden + 1
      end
    end
  end
  if not read_layers(state, c, budget) then return nil end
  local width = state.x1 - state.x0
  while state.row < state.y1 do
    if budget.left <= 0 then return nil end
    local y = state.row
    local cells = { string.format("%" .. (LABEL_WIDTH - 1) .. "d ", y) }
    local row = state.grid[y] or {}
    for x = state.x0, state.x1 - 1 do cells[#cells + 1] = row[x] or under_glyph(state, x, y) or ". " end
    state.lines[#state.lines + 1] = table.concat(cells)
    row_data(state, y, row)
    state.row, budget.left = y + 1, budget.left - M.PER_ROW - math.ceil(width / 16)
  end
  local top, units = axis(state)
  local lines = { top, units }
  for _, line in ipairs(state.lines) do lines[#lines + 1] = line end
  local legend = legend_rows(state)
  legend[". "] = MEANING["."]
  -- Resources: one row each (most tiles first) and its letter's legend.
  local resources
  if state.layers.resources then
    resources = {}
    for _, r in pairs(state.res_names) do
      resources[#resources + 1] = { name = r.name, glyph = r.glyph, tiles = r.tiles, amount = r.amount,
        covered = r.covered, infinite = r.infinite, runs = r.runs }
      legend[r.glyph .. "#"] = "resource (the digit is its amount level: " .. level_text(r) .. "): " .. r.name
    end
    table.sort(resources, function(a, b)
      if a.tiles ~= b.tiles then return a.tiles > b.tiles end
      return a.name < b.name
    end)
  end
  local terrain
  if state.layers.terrain then
    local tiles_n = 0
    for _, n in pairs(state.liquid_names) do tiles_n = tiles_n + n end
    terrain = { liquid = { tiles = tiles_n, names = state.liquid_names, covered = state.liquid_covered or 0,
      runs = state.liquid_runs or {} }, cliffs = { count = state.cliff_count, positions = state.cliffs,
      omitted = state.cliff_count > #state.cliffs and state.cliff_count - #state.cliffs or nil },
      trees = state.trees, rocks = state.rocks }
  end
  local layers = {}
  for _, name in ipairs({ "entities", "terrain", "resources" }) do if state.layers[name] then layers[#layers + 1] = name end end
  return {
    layers = layers, resources = resources, terrain = terrain,
    tick = game.tick, surface = state.surface,
    first_tick = state.first_tick ~= game.tick and state.first_tick or nil,
    scope = "own_force_charted_at_source_tick",
    area = { left_top = { x = state.x0, y = state.y0 }, right_bottom = { x = state.x1, y = state.y1 } },
    width = state.x1 - state.x0, height = state.y1 - state.y0, cell = "2 characters per tile; row label is y, header is x",
    lines = lines, legend = legend, machines = state.machines,
    omitted_machines = state.omitted_machines > 0 and state.omitted_machines or nil,
    hidden = state.hidden > 0 and state.hidden or nil,
  }
end

M.job = { start = start, step = step }

return M
