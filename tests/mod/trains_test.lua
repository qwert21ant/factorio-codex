-- trains.lua: train rows, the arrival/departure ring with laps and stays,
-- the no-fuel check, the train_schedule step (read back, restored when the
-- game keeps it otherwise) and couple_rolling_stock; and the train stop's
-- station settings (entity_settings.lua). States and side facts are those a
-- native 2.0.77 run showed: a 1-4-1 train arrives (wait_station) and leaves
-- (wait_station -> no_path or on_the_path).
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path
local mock = dofile(here .. "/factorio_api_mock.lua")

local failures = 0
local function check(cond, what)
  if cond then print("ok   " .. what) else failures = failures + 1; print("FAIL " .. what) end
end

_G.storage = { registry = { force = "player" } }
_G.defines = {
  train_state = { on_the_path = 0, no_schedule = 1, no_path = 2, arrive_signal = 3, wait_signal = 4, arrive_station = 5,
    wait_station = 6, manual_control_stop = 7, manual_control = 8, destination_full = 9 },
  inventory = { cargo_wagon = 2, fuel = 1 }, rail_direction = { front = 0, back = 1 },
}
_G.prototypes = { item = {}, entity = {} }

local own = mock.force({ name = "player" })
local surface = mock.surface({ index = 1, name = "nauvis" })
local body = { valid = true, force = own, surface = surface, position = { x = 0, y = 0 } }
local walked = 0
package.loaded["scripts.companion"] = { require_companion = function() return body end, get = function() return body end }
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
package.loaded["scripts.actions.approach"] = { ensure_entity = function() walked = walked + 1; return "ok" end }
package.loaded["scripts.surfaces"] = {
  target = function() return { surface = surface, force = own, ref = "nauvis" } end,
  charted = function() return true end,
}

local function inventory(rows, slots)
  return mock.inventory({ get_contents = function() return rows end, count_empty_stacks = function() return slots or 0 end })
end

local units = 0
local function car(name, kind, x, orientation, extra)
  units = units + 1
  local values = { valid = true, name = name, type = kind, position = { x = x, y = 1 }, orientation = orientation,
    force = own, surface = surface, unit_number = units }
  for k, v in pairs(extra or {}) do values[k] = v end
  return mock.entity(values)
end

local records = {}
local schedule_calls = {}
local schedule = mock.schedule({
  current = 1, interrupt_count = 0, group = "",
  get_records = function() return records end,
  get_record = function(i) return records[i] end,
  get_record_count = function() return #records end,
  clear_records = function() records = {}; schedule_calls[#schedule_calls + 1] = "clear" end,
  add_record = function(r)
    local waits = {}
    for i, w in ipairs(r.wait_conditions or {}) do
      waits[i] = { type = w.type, compare_type = w.compare_type or "and", ticks = w.ticks, condition = w.condition }
    end
    records[#records + 1] = { station = r.station, wait_conditions = waits, temporary = r.temporary or false }
  end,
  set_records = function(r) records = r end,
  go_to_station = function(i) schedule_calls[#schedule_calls + 1] = "go_to " .. i end,
  get_interrupts = function() return {} end, clear_interrupts = function() end, add_interrupt = function() end,
})

local L1 = car("locomotive", "locomotive", -178, 0.75, {
  get_fuel_inventory = function() return inventory({ { name = "coal", count = 50, quality = "normal" } }) end,
  burner = { remaining_burning_fuel = 2e6 } })
local W1 = car("cargo-wagon", "cargo-wagon", -171, 0.75, {
  get_inventory = function() return inventory({ { name = "iron-ore", count = 100, quality = "normal" } }, 38) end })
local L2 = car("locomotive", "locomotive", -164, 0.25, {
  get_fuel_inventory = function() return inventory({}) end, burner = { remaining_burning_fuel = 0 } })
local stop = car("train-stop", "train-stop", -181, 0, { backer_name = "Load" })
local train = mock.train({ id = 21, valid = true, state = defines.train_state.wait_station, manual_mode = false, speed = 0,
  front_stock = L1, back_stock = L2, carriages = { L1, W1, L2 },
  locomotives = { front_movers = { L1 }, back_movers = { L2 } },
  get_schedule = function() return schedule end, station = stop, path = nil, path_end_stop = nil, signal = nil })
_G.game = { tick = 500, train_manager = mock.train_manager({
  get_trains = function() return { train } end,
  get_train_by_id = function(id) return id == 21 and train or nil end }) }

local trains = require("scripts.trains")

-- Rows.
local status = trains.status({})
local row = status.trains[1]
check(#status.trains == 1 and row.id == 21 and row.state == "wait_station" and row.station.name == "Load",
  "train_status names the train, its state by name and the station it stands at")
check(#row.cars == 3 and row.cars[1].facing == 12 and row.cars[3].facing == 4,
  "cars come in order with the heading each faces (a 1-4-1 has locomotives facing out)")
check(row.cars[2].cargo["iron-ore"] == 100 and row.cars[2].free_slots == 38 and row.cargo_items == 100,
  "a cargo wagon shows its cargo and free slots")
check(row.cars[1].fuel.coal == 50 and not row.cars[1].no_fuel and row.cars[3].no_fuel == true and not row.no_fuel,
  "each locomotive shows its fuel; a train is dry only when every locomotive is")
check(trains.status({ ids = { 99 } }).not_found[1] == 99, "an unknown id is not_found")

-- History: arrive, depart, arrive again; laps and stays.
trains.on_state_changed({ train = train, old_state = defines.train_state.arrive_station, tick = 497 })
train.state = defines.train_state.no_path
trains.on_state_changed({ train = train, old_state = defines.train_state.wait_station, tick = 797 })
train.state = defines.train_state.wait_station
trains.on_state_changed({ train = train, old_state = defines.train_state.arrive_station, tick = 2497 })
local history = trains.history({})
check(#history.rows == 4 and history.rows[1].event == "arrived" and history.rows[1].station == "Load"
  and history.rows[1].cargo["iron-ore"] == 100, "an arrival is a row with the station and the cargo")
check(history.rows[2].event == "departed" and history.rows[2].stayed_ticks == 300 and history.rows[3].event == "no_path",
  "leaving gives a departure with the stay, and no path its own row")
local lap = history.laps[1]
check(lap.station == "Load" and lap.arrivals == 2 and lap.average_lap_ticks == 2000 and lap.average_stay_ticks == 300,
  "laps: arrivals, the average time between them and the average stay")
local tick, stops = trains.event_state()
check(tick == 797 and #stops == 1 and stops[1].event == "no_path", "event_state carries the stop reasons only")
train.state = defines.train_state.no_path
trains.on_state_changed({ train = train, old_state = defines.train_state.manual_control, tick = 2600 })
trains.on_state_changed({ train = train, old_state = defines.train_state.no_schedule, tick = 2600 })
check(#trains.history({}).rows == 5 and #select(2, trains.event_state()) == 2, "the same stop reported twice in a tick is one row")
train.state = defines.train_state.wait_station
check(#trains.history({ train = 21 }).rows == 5 and #trains.history({ station = "Nowhere" }).rows == 0,
  "history filters by train and station")
for i = 1, trains.HISTORY_ROWS + 5 do trains._push({ event = "arrived", tick = 3000 + i, train = 7, station = "X" }) end
local kept = trains.history({ limit = 100 })
check(kept.kept == trains.HISTORY_ROWS and #kept.rows == 100 and kept.rows[100].tick == 3000 + trains.HISTORY_ROWS + 5,
  "the ring keeps the last 200 rows and reads the newest limit of them, oldest first")

-- No fuel: an automatic train standing still with every locomotive dry.
L1.get_fuel_inventory = function() return inventory({}) end
L1.burner = { remaining_burning_fuel = 0 }
train.state = defines.train_state.on_the_path
game.tick = 3600
trains.on_nth_fuel()
trains.on_nth_fuel()
local fuel_rows = 0
for _, r in ipairs(trains.history({ train = 21, limit = 100 }).rows) do if r.event == "no_fuel" then fuel_rows = fuel_rows + 1 end end
local stop_rows = select(2, trains.event_state())
check(fuel_rows == 1 and stop_rows[#stop_rows].event == "no_fuel", "a dry train standing still is noted once")

-- Alerts a player would see, from the trains themselves (a server-owned body
-- has no player alerts).
local alerts, read_trains = trains.alerts({ index = 1 }, {})
check(read_trains == 1 and alerts.train_out_of_fuel and alerts.train_out_of_fuel.count == 1
  and alerts.train_out_of_fuel.name == "locomotive" and alerts.train_no_path == nil,
  "a dry standing train is a train_out_of_fuel alert")
train.state = defines.train_state.no_path
alerts = trains.alerts({ index = 1 }, {})
check(alerts.train_no_path and alerts.train_no_path.count == 1 and alerts.train_no_path.position ~= nil
  and alerts.train_out_of_fuel == nil, "a train with no path is a train_no_path alert")
train.state = defines.train_state.on_the_path

-- Schedule step.
local spec = trains.schedule_action
local ok_v = pcall(spec.validate, { train = 21, x = 0, y = 0, mode = "automatic" }, 1)
check(not ok_v, "a schedule names its train one way")
local function run(step)
  spec.validate(step, 1)
  local task = spec.make_task(step)
  spec.runner.start(task)
  return spec.runner.tick(task)
end
local result = run({ train = 21, records = { { station = "Load", wait = { { type = "full" }, { type = "inactivity", ticks = 300, compare_type = "or" } } },
  { station = "Unload", wait = { { type = "empty" } } } }, mode = "automatic", go_to = 1 })
check(result.status == "done" and result.outcome.code == "SCHEDULE_SET" and #records == 2 and records[1].wait_conditions[2].compare_type == "or",
  "train_schedule writes the records and reads them back")
check(schedule_calls[#schedule_calls] == "go_to 1", "go_to heads for the record")
result = run({ train = 21, records = { { station = "Load", wait = { { type = "full" }, { type = "inactivity", ticks = 300, compare_type = "or" } } },
  { station = "Unload", wait = { { type = "empty" } } } } })
check(result.outcome.code == "SCHEDULE_UNCHANGED", "the same schedule again changes nothing")
local good = records
schedule.add_record = function(r) records[#records + 1] = { station = r.station, wait_conditions = {} } end
result = run({ train = 21, records = { { station = "Fuel", wait = { { type = "time", ticks = 60 } } } } })
check(result.status == "failed" and result.outcome.code == "SCHEDULE_REJECTED" and records == good,
  "a record the game keeps otherwise fails SCHEDULE_REJECTED and the old schedule is back")
result = run({ train = 21, go_to = 9 })
check(result.status == "failed" and result.outcome.code == "NO_SUCH_RECORD", "go_to past the records fails")
result = run({ train = 99, mode = "manual" })
check(result.status == "failed" and result.outcome.code == "NO_TRAIN", "an unknown train fails NO_TRAIN")

-- Coupling.
surface.find_entities_filtered = function() return { W1 } end
local coupled = {}
W1.get_connected_rolling_stock = function() return nil end
W1.connect_rolling_stock = function(side) coupled[#coupled + 1] = side; return side == 0 end
W1.disconnect_rolling_stock = function() return false end
W1.train = train
local cspec = trains.couple_action
local ctask = cspec.make_task({ x = -171, y = 1 })
cspec.runner.start(ctask)
local cres = cspec.runner.tick(ctask)
check(cres.outcome.code == "COUPLED" and cres.outcome.sides[1] == "front" and #coupled == 2 and walked > 0,
  "couple_rolling_stock walks to the car and couples it on the side that joins")
ctask = cspec.make_task({ x = -171, y = 1, connect = false, side = "back" })
cspec.runner.start(ctask)
cres = cspec.runner.tick(ctask)
check(cres.outcome.code == "NOT_COUPLED", "uncoupling where nothing is coupled changes nothing")

-- Station settings.
local entity_settings = require("scripts.entity_settings")
local limit, priority, name = 4294967295, 50, "Load"
local stop_entity = mock.entity({ valid = true, name = "train-stop", type = "train-stop" })
mock.read(stop_entity, "trains_limit", function() return limit end)
mock.write(stop_entity, "trains_limit", function(v) limit = v or 4294967295 end)
mock.read(stop_entity, "train_stop_priority", function() return priority end)
mock.write(stop_entity, "train_stop_priority", function(v) priority = v end)
mock.read(stop_entity, "backer_name", function() return name end)
mock.write(stop_entity, "backer_name", function(v) name = v end)
check(entity_settings.current(stop_entity).station.trains_limit == false and entity_settings.read(stop_entity).station.name == "Load",
  "a stop without a limit reads trains_limit false; its name is a setting")
entity_settings.validate({ station = { name = "Ore", trains_limit = 1, priority = 60 } }, "settings")
local changed = entity_settings.apply(stop_entity, { station = { name = "Ore", trains_limit = 1, priority = 60 } })
check(#changed == 3 and name == "Ore" and limit == 1 and priority == 60, "configure sets a stop's name, limit and priority")
entity_settings.apply(stop_entity, { station = { trains_limit = false } })
check(limit == 4294967295, "trains_limit false removes the limit")
check(not pcall(entity_settings.validate, { station = { priority = 300 } }, "settings"), "a priority above 255 is refused")
local bp = entity_settings.to_blueprint({ station = { name = "Ore", trains_limit = 2, priority = 70 } }, {}, "train-stop")
check(bp.station == "Ore" and bp.manual_trains_limit == 2 and bp.priority == 70, "station settings go into a blueprint")
local back = entity_settings.from_blueprint({ station = "Ore", manual_trains_limit = 2, priority = 70 }, "train-stop")
check(back.station.name == "Ore" and back.station.trains_limit == 2 and back.station.priority == 70,
  "and come back from one")

mock.assert_clean()
if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("ALL TRAINS TESTS PASSED")
