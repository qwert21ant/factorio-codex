-- Electric poles as a graph, and what taking some away would cut off.
--
-- Two jobs over own poles in charted chunks; both only read the world.
--
-- power_graph {area | positions, surface?}: the poles in an area (at most
-- blueprints.MAX_SIDE a side, all charted) or at up to MAX_POSITIONS
-- positions, each with its network id, its supply distance and its copper
-- wire neighbours: `wires` lists every pole at the other end of a wire with
-- its name and position, by index (i) when it is among the poles read, else
-- marked outside with its network, and such a pole is a boundary one, so
-- the poles linking the area (or the positions) to the rest of the grid
-- show. A power switch is a
-- pole here with `switch_on`. networks has one row per network those poles
-- are on, from the registry's network aggregates (no walk): generators by
-- power kind, accumulators and consumers (counts), its nominal demand. With
-- an area it also counts the electric consumers inside by network and names
-- those on none (`unpowered`). Wires are the copper wire connectors
-- (LuaEntity.get_wire_connector, 2.0); supply areas are a separate fact:
-- a machine is on a network when a pole's supply square overlaps its box,
-- never by wire.
--
-- power_removal {positions | area (+ name), surface?}: a dry calculation of
-- removing poles. It walks the copper wires out from the poles next to the
-- removed ones, without them, one piece per neighbour (pieces that meet
-- merge), in turns so each piece is walked only until a generator (or, with
-- `generation: false` behind it, nothing) is found in the supply area of one
-- of its poles: such a piece keeps power. A piece whose walk ends without
-- one is cut off: its poles are listed. A piece the walk could not finish
-- (MAX_WALK poles, or wires into uncharted land or another force) is
-- unknown. Then every electric consumer in the supply area of a removed or
-- cut-off pole is checked against the poles left standing around it: it
-- loses power when only removed poles (uncovered) or cut-off poles
-- (isolated) cover it, and may when only unknown pieces do. Consumers on a
-- network that had no generator before are not listed (nothing changes for
-- them). Accumulators alone do not count as generation; a piece with some
-- says so (`accumulators`), since it runs only until they drain.
--
-- Budgets: about PER_POLE work items a pole read or walked and
-- PER_CANDIDATE a consumer checked, spread over ticks as a job.
local surfaces = require("scripts.surfaces")
local blueprints = require("scripts.blueprints")
local registry = require("scripts.registry")

local M = {}

M.MAX_POSITIONS = 64
M.MAX_POLES = 256 -- poles one power_graph lists; the rest are counted
M.MAX_REMOVED = 256
M.MAX_WALK = 3000 -- poles one power_removal walks
M.MAX_CANDIDATES = 2000 -- consumers it checks
M.MAX_ROWS = 64 -- rows of each list in a reply; the rest are counted
M.PER_POLE = 6
M.PER_CANDIDATE = 4
M.PER_AREA_ENTITY = 1

local POLE_TYPES = { "electric-pole", "power-switch" }
-- Electric producers (the registry's power kinds) and accumulators.
local PRODUCER_TYPES = { "solar-panel", "generator", "burner-generator", "fusion-generator", "lightning-attractor",
  "electric-energy-interface" }
local NOT_CONSUMERS = { ["electric-pole"] = true, ["power-switch"] = true, accumulator = true,
  ["solar-panel"] = true, generator = true, ["burner-generator"] = true, ["fusion-generator"] = true,
  ["lightning-attractor"] = true, ["electric-energy-interface"] = true, character = true,
  ["entity-ghost"] = true, ["tile-ghost"] = true }

local function read(fn)
  local ok, value = pcall(fn)
  if ok then return value end
end

local function round1(v) return math.floor(v * 10 + 0.5) / 10 end
local function at(position) return { x = round1(position.x), y = round1(position.y) } end

local function charted(state, c, position)
  local cx, cy = math.floor(position.x / 32), math.floor(position.y / 32)
  local key = cx .. "," .. cy
  local known = state.chunks[key]
  if known == nil then
    known = surfaces.charted(c.force, c.surface, cx, cy, state.platform)
    state.chunks[key] = known
  end
  return known
end

local function own(state, c, e)
  return e and e.valid and e.force == c.force and charted(state, c, e.position)
end

-- The copper connectors of a pole (one) or a power switch (left, right).
local function copper_ids(e)
  local ids = defines.wire_connector_id
  if e.type == "power-switch" then return { ids.power_switch_left_copper, ids.power_switch_right_copper } end
  return { ids.pole_copper }
end

-- The entities (with the connector) a connector's copper wires reach.
local function wired(e, id)
  local list = {}
  local connector = read(function() return e.get_wire_connector(id, false) end)
  if not connector then return list end
  for _, connection in ipairs(read(function() return connector.connections end) or {}) do
    local target = connection.target
    local owner = target and read(function() return target.owner end)
    if owner and owner.valid then
      list[#list + 1] = { entity = owner, id = read(function() return target.wire_connector_id end) }
    end
  end
  return list
end

-- Every entity wired to any of e's copper connectors.
local function neighbours(e)
  local list, seen = {}, {}
  for _, id in ipairs(copper_ids(e)) do
    for _, row in ipairs(wired(e, id)) do
      local unit = row.entity.unit_number
      if unit and not seen[unit] then seen[unit] = true; list[#list + 1] = row.entity end
    end
  end
  return list
end

local function supply_distance(e)
  if e.type ~= "electric-pole" then return 0 end
  return read(function() return e.prototype.get_supply_area_distance(e.quality) end)
    or read(function() return e.prototype.get_supply_area_distance("normal") end) or 0
end

local function supply_area(e, d)
  d = d or supply_distance(e)
  local p = e.position
  return { left_top = { x = p.x - d, y = p.y - d }, right_bottom = { x = p.x + d, y = p.y + d } }
end

local function overlaps(area, box)
  return box.left_top.x < area.right_bottom.x and box.right_bottom.x > area.left_top.x
    and box.left_top.y < area.right_bottom.y and box.right_bottom.y > area.left_top.y
end

-- The widest supply area of any pole prototype at any quality: how far a
-- pole may stand from a machine it covers.
local widest
local function widest_supply()
  if widest then return widest end
  local best = 0
  local ok, poles = pcall(prototypes.get_entity_filtered, { { filter = "type", type = "electric-pole" } })
  local ok_q, qualities = pcall(function() return prototypes.quality end)
  if not (ok_q and qualities) then qualities = { normal = true } end
  for _, proto in pairs(ok and poles or {}) do
    for quality in pairs(qualities) do
      best = math.max(best, read(function() return proto.get_supply_area_distance(quality) end) or 0)
    end
  end
  widest = best > 0 and best or 10
  return widest
end

-- Whether entities of this name draw electric power (cached by name).
local electric_names = {}
local function consumer(e)
  if NOT_CONSUMERS[e.type] then return false end
  local known = electric_names[e.name]
  if known == nil then
    known = read(function() return e.prototype.electric_energy_source_prototype ~= nil end) == true
    electric_names[e.name] = known
  end
  return known
end

-- One registry network as a row: generators by kind, accumulators,
-- consumers (counts) and nominal demand.
local function network_row(net)
  local generators, sources = {}, 0
  for kind, source in pairs(net.sources or {}) do
    if source.count > 0 then generators[kind] = source.count; sources = sources + source.count end
  end
  local accumulators = net.accumulators and net.accumulators.count or 0
  return { id = net.id, generators = generators, has_generation = sources > 0, accumulators = accumulators,
    consumers = math.max(0, (net.members or 0) - sources - accumulators), demand_w = math.floor((net.demand_w or 0) + 0.5) }
end

local function registry_networks(surface_index)
  local by_id = {}
  for _, net in ipairs(registry.networks(surface_index)) do by_id[net.id] = net end
  return by_id
end

local function positions_of(params, label)
  local positions = params.positions
  if type(positions) ~= "table" or #positions == 0 then error(label .. " needs area or a non-empty positions list", 0) end
  if #positions > M.MAX_POSITIONS then error(label .. " takes at most " .. M.MAX_POSITIONS .. " positions", 0) end
  for _, p in ipairs(positions) do
    if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then
      error(label .. " positions must be {x, y}", 0)
    end
  end
  return positions
end

-- The own pole (or power switch) nearest a position, within 0.75 tiles, in
-- a charted chunk; nil when there is none.
local function pole_at(state, c, p, types)
  if not charted(state, c, p) then return nil end
  local best, best_d
  for _, e in ipairs(c.surface.find_entities_filtered({ position = { x = p.x, y = p.y }, radius = 0.75,
    type = types or POLE_TYPES, force = c.force })) do
    local d = (e.position.x - p.x) ^ 2 + (e.position.y - p.y) ^ 2
    if e.valid and (not best_d or d < best_d) then best, best_d = e, d end
  end
  return best
end

local function base_state(params, label)
  local target = surfaces.target(params.surface)
  local c = { surface = target.surface, force = target.force }
  local state = { surface_index = target.surface.index, surface = target.ref, first_tick = game.tick,
    platform = surfaces.is_platform(target.surface), chunks = {} }
  if params.area ~= nil then
    if params.positions ~= nil then error(label .. " takes area or positions, not both", 0) end
    state.area = blueprints.area(c, params, label, state.platform)
  end
  return state, c
end

-- ------------------------------------------------------------ power_graph

local function graph_start(params)
  params = type(params) == "table" and params or {}
  local state, c = base_state(params, "power_graph")
  local found = {}
  if state.area then
    found = c.surface.find_entities_filtered({ area = state.area, type = POLE_TYPES, force = c.force })
  else
    local seen = {}
    state.missing = {}
    for _, p in ipairs(positions_of(params, "power_graph")) do
      local pole = pole_at(state, c, p)
      if pole and not seen[pole.unit_number] then seen[pole.unit_number] = true; found[#found + 1] = pole
      elseif not pole then state.missing[#state.missing + 1] = { x = p.x, y = p.y } end
    end
  end
  local poles, omitted = {}, 0
  for _, e in ipairs(found) do
    if own(state, c, e) then
      if #poles < M.MAX_POLES then poles[#poles + 1] = e else omitted = omitted + 1 end
    end
  end
  table.sort(poles, function(a, b)
    if a.position.y ~= b.position.y then return a.position.y < b.position.y end
    return a.position.x < b.position.x
  end)
  state.poles, state.omitted, state.next, state.rows = poles, omitted, 1, {}
  state.index = {}
  for i, e in ipairs(poles) do state.index[e.unit_number] = i end
  state.consumers = state.area and { next = 1 } or nil
  return state
end

local function graph_step(state, budget)
  local c = surfaces.job_context(state)
  while state.next <= #state.poles do
    if budget.left <= 0 then return nil end
    local i, e = state.next, state.poles[state.next]
    state.next, budget.left = i + 1, budget.left - M.PER_POLE
    if e.valid then
      local row = { i = i, name = e.name, position = at(e.position), network = read(function() return e.electric_network_id end) }
      if e.type == "power-switch" then row.switch_on = read(function() return e.power_switch_state end) == true
      else row.supply = supply_distance(e) end
      -- Every copper wire with the pole at its other end: i when that pole
      -- is listed, outside (and its network) when it is not.
      local wires = {}
      for _, other in ipairs(neighbours(e)) do
        local j = state.index[other.unit_number]
        if j then wires[#wires + 1] = { i = j, name = other.name, position = at(other.position) }
        elseif own(state, c, other) then
          wires[#wires + 1] = { name = other.name, position = at(other.position), outside = true,
            network = read(function() return other.electric_network_id end) }
          row.boundary = true
        else
          row.hidden_wires = (row.hidden_wires or 0) + 1
        end
      end
      table.sort(wires, function(a, b)
        if (a.i ~= nil) ~= (b.i ~= nil) then return a.i ~= nil end
        if a.i and b.i then return a.i < b.i end
        if a.position.y ~= b.position.y then return a.position.y < b.position.y end
        return a.position.x < b.position.x
      end)
      row.wires = wires
      state.rows[#state.rows + 1] = row
    end
  end
  -- An area: the electric consumers in it, by network.
  local scan = state.consumers
  if scan then
    if not scan.found then
      if budget.left <= 0 then return nil end
      scan.found = c.surface.find_entities_filtered({ area = state.area, force = c.force })
      scan.by_network, scan.unpowered, scan.omitted = {}, {}, 0
      budget.left = budget.left - 4
    end
    while scan.next <= #scan.found do
      if budget.left <= 0 then return nil end
      local e = scan.found[scan.next]
      scan.next, budget.left = scan.next + 1, budget.left - M.PER_AREA_ENTITY
      if e.valid and consumer(e) then
        local id = read(function() return e.electric_network_id end)
        if id then scan.by_network[id] = (scan.by_network[id] or 0) + 1
        elseif #scan.unpowered < M.MAX_ROWS then scan.unpowered[#scan.unpowered + 1] = { name = e.name, position = at(e.position) }
        else scan.omitted = scan.omitted + 1 end
      end
    end
  end
  -- One row per network the poles (and an area's consumers) are on.
  local known = registry_networks(state.surface_index)
  local ids, listed = {}, {}
  local function note(id) if id and not listed[id] then listed[id] = true; ids[#ids + 1] = id end end
  local poles_on = {}
  for _, row in ipairs(state.rows) do
    note(row.network)
    if row.network then poles_on[row.network] = (poles_on[row.network] or 0) + 1 end
  end
  for id in pairs(scan and scan.by_network or {}) do note(id) end
  table.sort(ids)
  local networks = {}
  for _, id in ipairs(ids) do
    local net = known[id]
    local row = net and network_row(net) or { id = id }
    row.poles_listed = poles_on[id] or 0
    if scan then row.consumers_in_area = scan.by_network[id] or 0 end
    networks[#networks + 1] = row
  end
  local boundary = 0
  for _, row in ipairs(state.rows) do if row.boundary then boundary = boundary + 1 end end
  return {
    tick = game.tick, surface = state.surface,
    first_tick = state.first_tick ~= game.tick and state.first_tick or nil,
    scope = "own_force_charted_at_source_tick", area = state.area,
    poles = state.rows, boundary_poles = boundary,
    omitted_poles = state.omitted > 0 and state.omitted or nil,
    not_found = state.missing and state.missing[1] and state.missing or nil,
    networks = networks, registry_ready = registry.ready(),
    unpowered = scan and scan.unpowered or nil,
    omitted_unpowered = scan and scan.omitted > 0 and scan.omitted or nil,
  }
end

M.graph_job = { start = graph_start, step = graph_step }

-- ---------------------------------------------------------- power_removal

-- Pieces are labelled; meeting pieces merge (union-find over labels).
local function find(state, label)
  local parent = state.parent
  while parent[label] ~= label do
    parent[label] = parent[parent[label]]
    label = parent[label]
  end
  return label
end

local function union(state, a, b)
  a, b = find(state, a), find(state, b)
  if a == b then return a end
  if b < a then a, b = b, a end
  state.parent[b] = a
  local pa, pb = state.pieces[a], state.pieces[b]
  pa.powered = pa.powered or pb.powered
  pa.accumulators = pa.accumulators or pb.accumulators
  pa.hidden = pa.hidden + pb.hidden
  if pa.powered then pa.queue = {} else
    for _, node in ipairs(pb.queue) do pa.queue[#pa.queue + 1] = node end
  end
  pb.queue = {}
  return a
end

-- A walk node is a pole, or one side (copper connector) of an open power
-- switch: an open switch joins nothing across, a closed one is one node.
local function node_key(e, id)
  if e.type == "power-switch" and read(function() return e.power_switch_state end) ~= true then
    return e.unit_number .. ":" .. tostring(id)
  end
  return tostring(e.unit_number)
end

-- The nodes a node's copper wires reach: {entity, id (the far connector)}.
local function node_wires(e, key)
  local ids = copper_ids(e)
  local side = key:match(":(%d+)$")
  if side then ids = { tonumber(side) } end
  local list = {}
  for _, id in ipairs(ids) do
    for _, row in ipairs(wired(e, id)) do list[#list + 1] = row end
  end
  return list
end

-- Adds a standing node to a piece, or merges the piece it already is in.
-- Returns the piece's label after any merge.
local function reach(state, c, label, entity, id)
  if state.is_removed[entity.unit_number] then return label end
  if not own(state, c, entity) then
    local piece = state.pieces[find(state, label)]
    piece.hidden = piece.hidden + 1
    return label
  end
  local key = node_key(entity, id)
  local seen = state.visited[key]
  if seen then
    if find(state, seen) ~= find(state, label) then return union(state, seen, label) end
    return label
  end
  state.visited[key], state.entities[key] = label, entity
  local piece = state.pieces[find(state, label)]
  if not piece.powered then piece.queue[#piece.queue + 1] = key end
  return label
end

local function removal_start(params)
  params = type(params) == "table" and params or {}
  local state, c = base_state(params, "power_removal")
  local removed, missing, seen = {}, {}, {}
  if state.area then
    local filter = { area = state.area, type = "electric-pole", force = c.force }
    if params.name ~= nil then
      if type(params.name) ~= "string" then error("power_removal name must be a pole name", 0) end
      filter.name = params.name
    end
    for _, e in ipairs(c.surface.find_entities_filtered(filter)) do
      if own(state, c, e) and not seen[e.unit_number] then seen[e.unit_number] = true; removed[#removed + 1] = e end
    end
  else
    if params.name ~= nil then error("power_removal name goes with area", 0) end
    for _, p in ipairs(positions_of(params, "power_removal")) do
      local pole = pole_at(state, c, p, { "electric-pole" })
      if pole and not seen[pole.unit_number] then seen[pole.unit_number] = true; removed[#removed + 1] = pole
      elseif not pole then missing[#missing + 1] = { x = p.x, y = p.y } end
    end
  end
  if #removed == 0 then error("NO_POLES: no own electric pole found to remove (charted chunks only)", 0) end
  if #removed > M.MAX_REMOVED then
    error("power_removal takes at most " .. M.MAX_REMOVED .. " poles; this selection has " .. #removed, 0)
  end
  table.sort(removed, function(a, b)
    if a.position.y ~= b.position.y then return a.position.y < b.position.y end
    return a.position.x < b.position.x
  end)
  state.removed, state.missing, state.is_removed = removed, missing, seen
  state.parent, state.pieces, state.visited, state.entities, state.walked = {}, {}, {}, {}, 0
  state.truncated, state.hidden_neighbours = false, 0
  -- One piece per standing neighbour of a removed pole (pieces that meet
  -- merge as they are walked).
  for _, e in ipairs(removed) do
    for _, row in ipairs(wired(e, defines.wire_connector_id.pole_copper)) do
      local other = row.entity
      if not seen[other.unit_number] then
        if not own(state, c, other) then
          state.hidden_neighbours = state.hidden_neighbours + 1
        elseif not state.visited[node_key(other, row.id)] then
          local label = #state.pieces + 1
          state.parent[label] = label
          state.pieces[label] = { queue = {}, powered = false, accumulators = false, hidden = 0, seed = at(other.position) }
          reach(state, c, label, other, row.id)
        end
      end
    end
  end
  state.phase = "walk"
  return state
end

-- Walks one node of a piece: a generator or accumulator in its supply area
-- (poles only), then its wires.
local function walk_node(state, c, label, key)
  local e = state.entities[key]
  state.walked = state.walked + 1
  if not (e and e.valid) then return end
  local piece = state.pieces[label]
  if e.type == "electric-pole" then
    local area = supply_area(e)
    local producers = read(function()
      return c.surface.count_entities_filtered({ area = area, type = PRODUCER_TYPES, force = c.force, limit = 1 })
    end) or 0
    if producers > 0 then piece.powered = true; piece.queue = {}; return end
    if not piece.accumulators then
      local accumulators = read(function()
        return c.surface.count_entities_filtered({ area = area, type = "accumulator", force = c.force, limit = 1 })
      end) or 0
      if accumulators > 0 then piece.accumulators = true end
    end
  end
  for _, row in ipairs(node_wires(e, key)) do
    label = reach(state, c, label, row.entity, row.id)
    if state.pieces[find(state, label)].powered then return end
  end
end

-- One node of every open piece in turn, until each piece keeps power or
-- runs out of poles; false when the tick's budget ran out first.
local function removal_walk(state, c, budget)
  while true do
    local open = {}
    for label = 1, #state.pieces do
      if find(state, label) == label then
        local piece = state.pieces[label]
        if not piece.powered and #piece.queue > 0 then open[#open + 1] = label end
      end
    end
    if #open == 0 then return true end
    for _, label in ipairs(open) do
      if state.walked >= M.MAX_WALK then state.truncated = true; return true end
      if budget.left <= 0 then return false end
      label = find(state, label)
      local piece = state.pieces[label]
      if not piece.powered and #piece.queue > 0 then
        budget.left = budget.left - M.PER_POLE
        walk_node(state, c, label, table.remove(piece.queue, 1))
      end
    end
  end
end

-- What became of a piece: powered (a generator found), cut_off (walked to
-- its end without one) or unknown (cap, or wires the walk may not follow).
local function piece_state(state, label)
  local piece = state.pieces[find(state, label)]
  if piece.powered then return "powered" end
  if #piece.queue > 0 or piece.hidden > 0 then return "unknown" end
  return "cut_off"
end

-- The consumers to check: those in the supply area of a removed pole or a
-- pole of a cut-off or unknown piece.
local function removal_candidates(state, c, budget)
  local scan = state.scan
  if not scan then
    local sources = {}
    for _, e in ipairs(state.removed) do sources[#sources + 1] = e end
    for _, row in ipairs(state.cut) do sources[#sources + 1] = row.entity end
    for _, e in ipairs(state.unsure) do sources[#sources + 1] = e end
    scan = { sources = sources, next = 1, seen = {}, list = {}, omitted = 0 }
    state.scan = scan
  end
  while scan.next <= #scan.sources do
    if budget.left <= 0 then return false end
    local e = scan.sources[scan.next]
    scan.next, budget.left = scan.next + 1, budget.left - M.PER_POLE
    if e.valid and e.type == "electric-pole" then
      for _, found in ipairs(c.surface.find_entities_filtered({ area = supply_area(e), force = c.force })) do
        local unit = found.unit_number
        if unit and not scan.seen[unit] and found.valid and consumer(found) then
          scan.seen[unit] = true
          if #scan.list < M.MAX_CANDIDATES then scan.list[#scan.list + 1] = found
          else scan.omitted = scan.omitted + 1 end
        end
      end
    end
  end
  return true
end

-- Whether each candidate keeps a standing pole of a powered piece (or one
-- the walk never reached: it is on another network or a piece that found
-- its generator early) over it.
local function removal_check(state, c, budget)
  local check = state.check
  if not check then
    check = { next = 1, lost = {}, maybe = {}, by_name = {}, lost_count = 0, maybe_count = 0, reach = widest_supply() }
    state.check = check
  end
  local list = state.scan.list
  while check.next <= #list do
    if budget.left <= 0 then return false end
    local e = list[check.next]
    check.next, budget.left = check.next + 1, budget.left - M.PER_CANDIDATE
    if e.valid and own(state, c, e) then
      local network = read(function() return e.electric_network_id end)
      local net = network and state.known[network]
      -- Unpowered already (on no network, or one without a generator): unchanged.
      if network and not (net and not network_row(net).has_generation) then
        local box, r = e.bounding_box, check.reach
        local near = c.surface.find_entities_filtered({ area = { { box.left_top.x - r, box.left_top.y - r },
          { box.right_bottom.x + r, box.right_bottom.y + r } }, type = "electric-pole", force = c.force })
        local keeps, unknown, isolated = false, false, false
        for _, pole in ipairs(near) do
          if pole.valid and not state.is_removed[pole.unit_number] and overlaps(supply_area(pole), box) then
            local label = state.visited[tostring(pole.unit_number)]
            local status = label and piece_state(state, label) or "powered"
            if status == "powered" then keeps = true; break
            elseif status == "unknown" then unknown = true
            else isolated = true end
          end
        end
        if not keeps then
          local row = { name = e.name, position = at(e.position), reason = isolated and "isolated" or "uncovered" }
          if unknown then
            check.maybe_count = check.maybe_count + 1
            if #check.maybe < M.MAX_ROWS then check.maybe[#check.maybe + 1] = row end
          else
            check.lost_count = check.lost_count + 1
            check.by_name[e.name] = (check.by_name[e.name] or 0) + 1
            if #check.lost < M.MAX_ROWS then check.lost[#check.lost + 1] = row end
          end
        end
      end
    end
  end
  return true
end

local function removal_result(state)
  local pieces, by_label = {}, {}
  local keys = {}
  for key in pairs(state.visited) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local root = find(state, state.visited[key])
    local row = by_label[root]
    if not row then
      local piece = state.pieces[root]
      row = { label = root, state = piece_state(state, root), poles_reached = 0, from = piece.seed }
      if piece.accumulators then row.accumulators = true end
      if piece.hidden > 0 then row.hidden_wires = piece.hidden end
      by_label[root] = row
      pieces[#pieces + 1] = row
    end
    row.poles_reached = row.poles_reached + 1
  end
  table.sort(pieces, function(a, b) return a.label < b.label end)
  local unknown = 0
  for _, row in ipairs(pieces) do
    row.label = nil
    if row.state == "unknown" then unknown = unknown + 1 end
  end
  local cut = {}
  for i = 1, math.min(#state.cut, M.MAX_ROWS) do cut[i] = state.cut[i].row end
  local removed, networks, seen = {}, {}, {}
  for _, e in ipairs(state.removed) do
    if #removed < M.MAX_ROWS then removed[#removed + 1] = { name = e.name, position = at(e.position) } end
    local id = e.valid and read(function() return e.electric_network_id end)
    if id and not seen[id] then
      seen[id] = true
      local net = state.known[id]
      networks[#networks + 1] = net and network_row(net) or { id = id }
    end
  end
  table.sort(networks, function(a, b) return a.id < b.id end)
  local check = state.check
  return {
    tick = game.tick, surface = state.surface,
    first_tick = state.first_tick ~= game.tick and state.first_tick or nil,
    scope = "own_force_charted_at_source_tick", dry_run = true,
    removed = removed, removed_count = #state.removed,
    not_found = state.missing[1] and state.missing or nil,
    networks_before = networks, registry_ready = registry.ready(),
    pieces = pieces, unknown_pieces = unknown > 0 and unknown or nil,
    hidden_neighbours = state.hidden_neighbours > 0 and state.hidden_neighbours or nil,
    cut_off_poles = cut, cut_off_pole_count = #state.cut,
    consumers_losing_power = check.lost, consumers_losing_power_count = check.lost_count,
    losing_by_name = check.by_name,
    consumers_maybe_losing_power = check.maybe[1] and check.maybe or nil,
    consumers_maybe_losing_power_count = check.maybe_count > 0 and check.maybe_count or nil,
    poles_walked = state.walked, max_walk = M.MAX_WALK, truncated = state.truncated,
    omitted_consumers = state.scan.omitted > 0 and state.scan.omitted or nil,
  }
end

local function removal_step(state, budget)
  local c = surfaces.job_context(state)
  if state.phase == "walk" then
    if not removal_walk(state, c, budget) then return nil end
    -- The cut-off nodes, in a stable order (a switch side counts once per side).
    -- The poles of unknown pieces are checked too: their consumers may lose
    -- power.
    local keys, cut, unsure = {}, {}, {}
    for key, label in pairs(state.visited) do
      if piece_state(state, label) ~= "powered" then keys[#keys + 1] = key end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
      local e = state.entities[key]
      if e and e.valid then
        if piece_state(state, state.visited[key]) == "cut_off" then
          cut[#cut + 1] = { entity = e, row = { name = e.name, position = at(e.position) } }
        else
          unsure[#unsure + 1] = e
        end
      end
    end
    state.cut, state.unsure, state.known = cut, unsure, registry_networks(state.surface_index)
    budget.left = budget.left - math.ceil(#keys / 4)
    state.phase = "scan"
  end
  if state.phase == "scan" then
    if not removal_candidates(state, c, budget) then return nil end
    state.phase = "check"
  end
  if not removal_check(state, c, budget) then return nil end
  return removal_result(state)
end

M.removal_job = { start = removal_start, step = removal_step }

return M
