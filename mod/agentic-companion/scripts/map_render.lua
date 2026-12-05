-- map_render {area, surface?}: a text map of the own entities in one
-- charted area (at most MAX_SIDE tiles a side), two characters a tile, with
-- labelled axes and a legend of only the glyphs it uses. A reading of what
-- stands there, never a judgement or a plan.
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
-- PER_ENTITY work items an entity and PER_ROW a row, over ticks as a job.
local surfaces = require("scripts.surfaces")
local blueprints = require("scripts.blueprints")

local M = {}

M.MAX_SIDE = 64
M.MAX_MACHINES = 96
M.PER_ENTITY = 2
M.PER_ROW = 2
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

local function start(params)
  params = type(params) == "table" and params or {}
  if params.area == nil then error("map_render needs area {left_top, right_bottom}", 0) end
  local target = surfaces.target(params.surface)
  local c = { surface = target.surface, force = target.force }
  local platform = surfaces.is_platform(target.surface)
  local area = blueprints.area(c, params, "map_render", platform)
  local x0, y0 = math.floor(area.left_top.x), math.floor(area.left_top.y)
  local x1 = math.min(math.ceil(area.right_bottom.x), x0 + M.MAX_SIDE)
  local y1 = math.min(math.ceil(area.right_bottom.y), y0 + M.MAX_SIDE)
  return { surface_index = target.surface.index, surface = target.ref, first_tick = game.tick, platform = platform,
    x0 = x0, y0 = y0, x1 = x1, y1 = y1, grid = {}, legend = {}, machines = {}, omitted_machines = 0, numbered = 0,
    hidden = 0, next = 1, row = y0, lines = {} }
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

local function step(state, budget)
  local c = surfaces.job_context(state)
  if not state.found then
    if budget.left <= 0 then return nil end
    local area = { left_top = { x = state.x0, y = state.y0 }, right_bottom = { x = state.x1, y = state.y1 } }
    state.found = c.surface.find_entities_filtered({ area = area, force = c.force })
    local tiles_n = (state.x1 - state.x0) * (state.y1 - state.y0)
    budget.left = budget.left - 3 * math.ceil(tiles_n / AREA_TILES_PER_WORK)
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
  while state.row < state.y1 do
    if budget.left <= 0 then return nil end
    local y = state.row
    local cells = { string.format("%" .. (LABEL_WIDTH - 1) .. "d ", y) }
    local row = state.grid[y] or {}
    for x = state.x0, state.x1 - 1 do cells[#cells + 1] = row[x] or ". " end
    state.lines[#state.lines + 1] = table.concat(cells)
    state.row, budget.left = y + 1, budget.left - M.PER_ROW
  end
  local top, units = axis(state)
  local lines = { top, units }
  for _, line in ipairs(state.lines) do lines[#lines + 1] = line end
  local legend = legend_rows(state)
  legend[". "] = MEANING["."]
  return {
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
