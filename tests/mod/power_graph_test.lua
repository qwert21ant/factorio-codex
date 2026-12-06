-- Poles as a graph and the dry pole removal (power_graph.lua): copper wires
-- through wire connectors (2.0), neighbours beyond the poles read, network
-- rows from the registry, and which poles and consumers a removal cuts off,
-- including accumulators, open and closed power switches and wires into
-- land the walk may not read.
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
_G.defines = { inventory = { fuel = 1, chest = 1 }, entity_status = {},
  wire_connector_id = { pole_copper = 6, power_switch_left_copper = 7, power_switch_right_copper = 8 } }
_G.game = { tick = 500 }
_G.prototypes = { quality = { normal = true },
  get_entity_filtered = function() return { ["small-electric-pole"] = { get_supply_area_distance = function() return 2.5 end } } end }
_G.storage = { registry = { ready = true, networks = {
  [1] = { id = 1, surface = 1, members = 6, sources = { steam = { count = 1, nameplate_w = 900000 } }, demand_w = 450000,
    starved = 0, accumulators = { count = 1, capacity_j = 5000000, stored_j = 0 } },
  [2] = { id = 2, surface = 1, members = 1, sources = {}, demand_w = 0, starved = 0, accumulators = { count = 0 } },
} } }

local uncharted = {}
local force = mock.force({ is_chunk_charted = function(_, chunk) return not uncharted[chunk.x .. "," .. chunk.y] end })
local other_force = mock.force({ is_chunk_charted = function() return true end })

local world = {}
local function area_of(filter)
  local a = filter.area
  if not a then return nil end
  local lt, rb = a.left_top or a[1], a.right_bottom or a[2]
  return { lt.x or lt[1], lt.y or lt[2], rb.x or rb[1], rb.y or rb[2] }
end
local function matches(e, filter)
  if filter.force and e.force ~= filter.force then return false end
  if filter.name and e.name ~= filter.name then return false end
  if filter.type then
    local types = type(filter.type) == "table" and filter.type or { filter.type }
    local hit = false
    for _, t in ipairs(types) do if t == e.type then hit = true end end
    if not hit then return false end
  end
  local a = area_of(filter)
  if a then
    local box = e.bounding_box
    if not (box.left_top.x < a[3] and box.right_bottom.x > a[1] and box.left_top.y < a[4] and box.right_bottom.y > a[2]) then
      return false
    end
  end
  if filter.position then
    local dx, dy = e.position.x - filter.position.x, e.position.y - filter.position.y
    if math.sqrt(dx * dx + dy * dy) > (filter.radius or 0.5) then return false end
  end
  return true
end
local surface = mock.surface({
  index = 1, name = "nauvis",
  find_entities_filtered = function(filter)
    local found = {}
    for _, e in ipairs(world) do if e.valid and matches(e, filter) then found[#found + 1] = e end end
    return found
  end,
  count_entities_filtered = function(filter)
    local n = 0
    for _, e in ipairs(world) do if e.valid and matches(e, filter) then n = n + 1 end end
    if filter.limit then n = math.min(n, filter.limit) end
    return n
  end,
})

local units = 0
local electric_proto = mock.entity_prototype({ electric_energy_source_prototype = {} })
local plain_proto = mock.entity_prototype({})
local pole_proto = mock.entity_prototype({ get_supply_area_distance = function() return 2.5 end })

local function thing(name, kind, x, y, w, h, extra)
  units = units + 1
  local values = { valid = true, name = name, type = kind, force = force, surface = surface, unit_number = units,
    position = { x = x, y = y }, electric_network_id = 1,
    bounding_box = { left_top = { x = x - w / 2 + 0.1, y = y - h / 2 + 0.1 }, right_bottom = { x = x + w / 2 - 0.1, y = y + h / 2 - 0.1 } },
    prototype = kind == "assembling-machine" and electric_proto or plain_proto }
  for k, v in pairs(extra or {}) do values[k] = v end
  if values.no_network then values.no_network, values.electric_network_id = nil, nil end
  local e = mock.entity(values)
  world[#world + 1] = e
  return e
end

-- A pole with one copper connector; a power switch with two.
local function pole(x, y, name)
  local connectors = {}
  local e = thing(name or "small-electric-pole", "electric-pole", x, y, 1, 1, { prototype = pole_proto, quality = "normal",
    get_wire_connector = function(id) return connectors[id] end })
  connectors[6] = mock.wire_connector({ owner = e, wire_connector_id = 6, connections = {} })
  return e, connectors
end
local function switch(x, y, on)
  local connectors = {}
  local e = thing("power-switch", "power-switch", x, y, 2, 2, { power_switch_state = on,
    get_wire_connector = function(id) return connectors[id] end })
  connectors[7] = mock.wire_connector({ owner = e, wire_connector_id = 7, connections = {} })
  connectors[8] = mock.wire_connector({ owner = e, wire_connector_id = 8, connections = {} })
  return e, connectors
end
local function wire(a, b)
  table.insert(a.connections, { target = b })
  table.insert(b.connections, { target = a })
end

-- A row of small poles along y = 0.5: P1 x = 2.5 (a steam engine in its
-- supply area), P2 8.5, P3 14.5, P4 20.5, P5 26.5, wired in a chain, and P6
-- at (14.5, 8.5) wired to P3. Assemblers under P3, P4 and P5.
local p1, w1 = pole(2.5, 0.5)
local p2, w2 = pole(8.5, 0.5)
local p3, w3 = pole(14.5, 0.5)
local p4, w4 = pole(20.5, 0.5)
local p5, w5 = pole(26.5, 0.5)
local p6, w6 = pole(14.5, 8.5)
wire(w1[6], w2[6]); wire(w2[6], w3[6]); wire(w3[6], w4[6]); wire(w4[6], w5[6]); wire(w3[6], w6[6])
thing("steam-engine", "generator", 0.5, 0.5, 1, 1)
local asm_c = thing("assembling-machine-1", "assembling-machine", 14.5, 3, 3, 3)
local asm_a = thing("assembling-machine-1", "assembling-machine", 20.5, 3, 3, 3)
local asm_b = thing("assembling-machine-1", "assembling-machine", 26.5, 3, 3, 3)
local idle = thing("assembling-machine-1", "assembling-machine", 4.5, 12.5, 3, 3, { no_network = true })
local chest = thing("iron-chest", "container", 6.5, 6.5, 1, 1, { no_network = true })

body = mock.entity({ valid = true, position = { x = 0, y = 0 }, surface = surface, force = force })
local jobs = require("scripts.jobs")
local power_graph = require("scripts.power_graph")
local function by_position(rows, x, y)
  for _, row in ipairs(rows or {}) do if row.position.x == x and row.position.y == y then return row end end
end

-- ------------------------------------------------------------ power_graph

local graph = jobs.run_now(power_graph.graph_job, { area = { left_top = { x = 0, y = -4 }, right_bottom = { x = 18, y = 14 } } })
local g1, g2, g3 = by_position(graph.poles, 2.5, 0.5), by_position(graph.poles, 8.5, 0.5), by_position(graph.poles, 14.5, 0.5)
local g6 = by_position(graph.poles, 14.5, 8.5)
check(#graph.poles == 4 and g1 and g2 and g3 and g6 and g1.network == 1 and g1.supply == 2.5,
  "the poles in the area, each with its network and supply distance")
local function outside_of(row)
  local out = {}
  for _, w in ipairs(row.wires) do if w.outside then out[#out + 1] = w end end
  return out
end
check(#g2.wires == 2 and g2.wires[1].i and g2.wires[1].position.x == 2.5 and g2.wires[1].name == "small-electric-pole"
  and #g3.wires == 3 and #outside_of(g3) == 1 and outside_of(g3)[1].position.x == 20.5 and outside_of(g3)[1].network == 1
  and outside_of(g3)[1].i == nil and g3.boundary and #outside_of(g1) == 0 and not g1.boundary and graph.boundary_poles == 1,
  "wires name every neighbour with its position, by index when read; outside the ones beyond the area: the boundary")
local net = graph.networks[1]
check(#graph.networks == 1 and net.id == 1 and net.has_generation and net.generators.steam == 1 and net.accumulators == 1
  and net.consumers == 4 and net.poles_listed == 4 and net.consumers_in_area == 1,
  "one row per network: generators by kind, accumulators and consumers from the registry, consumers in the area")
check(graph.unpowered and #graph.unpowered == 1 and graph.unpowered[1].position.y == 12.5,
  "an electric consumer in the area on no network is unpowered (a chest is no consumer)")
local listed = jobs.run_now(power_graph.graph_job, { positions = { { x = 8.5, y = 0.5 }, { x = 14.5, y = 0.5 }, { x = 40, y = 40 } } })
local l1, l2 = listed.poles[1], listed.poles[2]
check(#listed.poles == 2 and #l1.wires == 2 and l1.wires[1].i == 2 and l1.wires[1].position.x == 14.5
  and l1.wires[2].outside and l1.wires[2].position.x == 2.5 and #l2.wires == 3 and #outside_of(l2) == 2
  and l2.wires[1].i == 1 and listed.boundary_poles == 2
  and listed.not_found and listed.not_found[1].x == 40 and listed.unpowered == nil,
  "positions read those poles' wires: those between them by index, the rest outside, all with positions")
local lone = jobs.run_now(power_graph.graph_job, { positions = { { x = 26.5, y = 0.5 } } })
check(#lone.poles == 1 and #lone.poles[1].wires == 1 and lone.poles[1].wires[1].position.x == 20.5
  and lone.poles[1].wires[1].outside and lone.poles[1].boundary,
  "a single listed pole still gives its wires, with where they lead")
local both = pcall(power_graph.graph_job.start, { area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 4, y = 4 } },
  positions = { { x = 1, y = 1 } } })
check(not both, "area or positions, not both")

-- ---------------------------------------------------------- power_removal

local cut = jobs.run_now(power_graph.removal_job, { positions = { { x = 14.5, y = 0.5 } } })
local states = {}
for _, piece in ipairs(cut.pieces) do states[piece.state] = (states[piece.state] or 0) + 1 end
check(cut.dry_run and cut.removed_count == 1 and states.powered == 1 and states.cut_off == 2 and #cut.pieces == 3,
  "removing P3 splits its network: the side with the engine keeps power, two pieces are cut off")
check(cut.cut_off_pole_count == 3 and by_position(cut.cut_off_poles, 20.5, 0.5) and by_position(cut.cut_off_poles, 26.5, 0.5)
  and by_position(cut.cut_off_poles, 14.5, 8.5) and not by_position(cut.cut_off_poles, 2.5, 0.5),
  "the cut-off poles are listed")
local lost_a, lost_c = by_position(cut.consumers_losing_power, 20.5, 3), by_position(cut.consumers_losing_power, 14.5, 3)
check(cut.consumers_losing_power_count == 3 and lost_a and lost_a.reason == "isolated" and lost_c and lost_c.reason == "uncovered"
  and cut.losing_by_name["assembling-machine-1"] == 3 and cut.networks_before[1].has_generation,
  "consumers under cut-off poles lose power (isolated), so does one only the removed pole covered (uncovered)")
check(cut.truncated == false and cut.consumers_maybe_losing_power == nil and cut.unknown_pieces == nil,
  "a walk that finished has no unknown pieces")

local end_cut = jobs.run_now(power_graph.removal_job, { positions = { { x = 20.5, y = 0.5 } } })
check(end_cut.cut_off_pole_count == 1 and end_cut.consumers_losing_power_count == 2
  and by_position(end_cut.consumers_losing_power, 20.5, 3).reason == "uncovered"
  and by_position(end_cut.consumers_losing_power, 26.5, 3).reason == "isolated"
  and not by_position(end_cut.consumers_losing_power, 14.5, 3),
  "removing P4 cuts off P5 only; the machine under P3 keeps power")

local battery = thing("accumulator", "accumulator", 28.5, 0.5, 1, 1)
local with_battery = jobs.run_now(power_graph.removal_job, { positions = { { x = 20.5, y = 0.5 } } })
local battery_piece
for _, piece in ipairs(with_battery.pieces) do if piece.state == "cut_off" then battery_piece = piece end end
check(battery_piece and battery_piece.accumulators == true and with_battery.consumers_losing_power_count == 2,
  "an accumulator is no generator: its piece is cut off and says it has accumulators")
battery.valid = false

-- A wire from P5 into another force's pole: that piece cannot be finished.
local foreign, wf = pole(32.5, 0.5)
foreign.force = other_force
wire(w5[6], wf[6])
local hidden = jobs.run_now(power_graph.removal_job, { positions = { { x = 20.5, y = 0.5 } } })
check(hidden.unknown_pieces == 1 and hidden.consumers_maybe_losing_power_count == 1
  and hidden.consumers_maybe_losing_power[1].position.x == 26.5 and hidden.consumers_losing_power_count == 1,
  "a piece wired into what the walk may not read is unknown; its consumers may lose power")
w5[6].connections[#w5[6].connections] = nil

-- Area with a name filter: every small pole in it.
local by_area = jobs.run_now(power_graph.removal_job, { area = { left_top = { x = 18, y = -2 }, right_bottom = { x = 30, y = 2 } },
  name = "small-electric-pole" })
check(by_area.removed_count == 2 and by_area.consumers_losing_power_count == 2 and #by_area.pieces == 1,
  "an area with a name removes every such pole in it")
local nothing = pcall(jobs.run_now, power_graph.removal_job, { positions = { { x = 60, y = 60 } } })
check(not nothing, "no pole found: refused")

-- A pole R wired to Q3, Q3 wired to a power switch's right side, whose left
-- side reaches Q1 with a solar panel under it. Removing R: Q3 keeps power
-- only while the switch is closed.
local q1, wq1 = pole(2.5, 40.5)
local s1, ws1 = switch(6, 40, false)
local q3, wq3 = pole(10.5, 40.5)
local r, wr = pole(14.5, 40.5)
thing("solar-panel", "solar-panel", 0.5, 40.5, 1, 1)
wire(wq1[6], ws1[7]); wire(ws1[8], wq3[6]); wire(wq3[6], wr[6])
local open = jobs.run_now(power_graph.removal_job, { positions = { { x = 14.5, y = 40.5 } } })
check(open.pieces[1].state == "cut_off" and open.cut_off_pole_count == 2,
  "an open power switch joins nothing across: the piece behind it is cut off")
s1.power_switch_state = true
local closed = jobs.run_now(power_graph.removal_job, { positions = { { x = 14.5, y = 40.5 } } })
check(closed.pieces[1].state == "powered" and closed.cut_off_pole_count == 0,
  "a closed power switch passes power: the same piece keeps it")
local switched = jobs.run_now(power_graph.graph_job, { positions = { { x = 6, y = 40 } } })
check(switched.poles[1].switch_on == true and #switched.poles[1].wires == 2 and switched.poles[1].wires[1].outside,
  "a power switch is read with switch_on")

-- The walk spreads over ticks within its budget.
local saved = power_graph.MAX_WALK
power_graph.MAX_WALK = 2
local short = jobs.run_now(power_graph.removal_job, { positions = { { x = 26.5, y = 0.5 } } })
check(short.truncated and short.poles_walked == 2 and short.pieces[1].state ~= "cut_off",
  "the walk stops at MAX_WALK poles and says so; unfinished pieces are not called cut off")
power_graph.MAX_WALK = saved
local _, ticks = jobs.run_now(power_graph.removal_job, { positions = { { x = 14.5, y = 0.5 } } })
check(ticks >= 1, "a removal runs as a job (" .. ticks .. " ticks)")

mock.assert_clean()
os.exit(failures == 0 and 0 or 1)
