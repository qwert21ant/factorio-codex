-- Trains: what the force's trains do, what they did, and the two writes a
-- player makes on them besides building: a schedule (with the mode and the
-- record to head for) and coupling.
--
--   train_status {surface?, ids?, area?, at?, limit?}
--       one compact row a train: id, cars in order (name, position, facing,
--       cargo or fluid, a locomotive's fuel), state (defines.train_state by
--       name), manual or automatic, speed (tiles/s), the record it heads for,
--       its schedule, the station it stands at, its path (destination stop
--       and the path's length), the signal it waits at, and stop reasons
--       (no_fuel). Only trains whose front car stands in charted land.
--   train_history {train?, station?, limit?, since_tick?}
--       the last arrivals, departures and stops (no_path,
--       destination_full, manual), oldest first, with cargo; and per train
--       and station the arithmetic over them: arrivals, the average time
--       between arrivals (a lap) and the average stay.
--   train_schedule (plan step): records, interrupts, group, mode, go_to.
--       It needs no walk: as in the game, a train's window opens from
--       anywhere (the map), so the step runs in its turn in the FIFO and
--       completes at once.
--   couple_rolling_stock (plan step): the body walks within reach of a car
--       and couples it to (or uncouples it from) its neighbours.
--
-- History is a ring of HISTORY_ROWS rows in storage, filled by
-- on_train_changed_state for own trains; nothing polls the trains. A stop
-- for no fuel has no state of its own: train_status reports it from the
-- locomotives (no_fuel), and the ring notes it when a train standing in
-- automatic mode on its path has no fuel left in any locomotive, read once
-- every FUEL_CHECK_TICKS for at most FUEL_CHECK_TRAINS trains.
local companion = require("scripts.companion")
local approach = require("scripts.actions.approach")
local surfaces = require("scripts.surfaces")
local items = require("scripts.items")

local M = {}

M.HISTORY_ROWS = 200
M.MAX_STATUS = 32
M.DEFAULT_STATUS = 10
M.MAX_HISTORY_READ = 100
M.FUEL_CHECK_TICKS = 300
M.FUEL_CHECK_TRAINS = 16
-- Stop events next_event reports (train_events in event_state).
M.STOP_EVENTS = { no_path = true, destination_full = true, no_fuel = true }
local CARGO_ROWS = 6

local function read(fn)
  local ok, value = pcall(fn)
  if ok then return value end
end

local function round2(v) return math.floor(v * 100 + 0.5) / 100 end
local function xy(p) return p and { x = round2(p.x), y = round2(p.y) } or nil end

local STATE_NAMES
local function state_name(state)
  if not STATE_NAMES then
    STATE_NAMES = {}
    for name, value in pairs(defines.train_state or {}) do STATE_NAMES[value] = name end
  end
  return STATE_NAMES[state] or tostring(state)
end
M.state_name = state_name

local function own_force_name()
  return storage.registry and storage.registry.force or "player"
end

local function data()
  storage.trains = storage.trains or { rows = {}, next = 1, count = 0, at = {}, fuel = {}, last_tick = nil,
    stops = { rows = {}, next = 1 } }
  return storage.trains
end

-- ----------------------------------------------------------------- reading

-- {item = count} of an inventory's contents (normal quality by name), the
-- CARGO_ROWS largest, and the total.
local function contents(inventory)
  local sums = items.sum_contents(inventory)
  local rows = {}
  local total = 0
  for key, count in pairs(sums) do rows[#rows + 1] = { key, count }; total = total + count end
  table.sort(rows, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
  local out = {}
  for i = 1, math.min(#rows, CARGO_ROWS) do out[rows[i][1]] = rows[i][2] end
  return out, total, math.max(0, #rows - CARGO_ROWS)
end
M.contents = contents

local function facing(e) return math.floor((read(function() return e.orientation end) or 0) * 16 + 0.5) % 16 end

-- A car: {name, position, facing, cargo?, fluid?, fuel?, burning?}.
local function car_row(e)
  local row = { name = e.name, position = xy(e.position), facing = facing(e) }
  local kind = e.type
  if kind == "cargo-wagon" then
    local inventory = read(function() return e.get_inventory(defines.inventory.cargo_wagon) end)
    local cargo, total, more = contents(inventory)
    row.cargo, row.items = cargo, total
    if more > 0 then row.omitted_cargo = more end
    row.free_slots = items.free_slots(inventory)
  elseif kind == "fluid-wagon" then
    local fluids = read(function() return e.get_fluid_contents() end) or {}
    local out = {}
    for name, amount in pairs(fluids) do out[name] = math.floor(amount + 0.5) end
    row.fluid = out
  elseif kind == "locomotive" then
    local fuel = read(function() return e.get_fuel_inventory() end)
    local list, total = contents(fuel)
    row.fuel, row.fuel_items = list, total
    local burner = read(function() return e.burner end)
    local remaining = burner and read(function() return burner.remaining_burning_fuel end) or 0
    row.burning_mj = math.floor((remaining or 0) / 1e5 + 0.5) / 10
    row.no_fuel = total == 0 and (remaining or 0) <= 0 or nil
  end
  return row
end

local function stop_row(stop)
  if not (stop and read(function() return stop.valid end)) then return nil end
  return { name = stop.backer_name, position = xy(stop.position) }
end

local function schedule_row(train, full)
  local schedule = read(function() return train.get_schedule() end)
  if not schedule then return nil end
  local records = read(function() return schedule.get_records() end) or {}
  local rows = {}
  for i, record in ipairs(records) do
    if full then
      rows[i] = { station = record.station, wait = record.wait_conditions or {}, temporary = record.temporary or nil,
        created_by_interrupt = record.created_by_interrupt or nil }
    else
      rows[i] = { station = record.station, waits = #(record.wait_conditions or {}), temporary = record.temporary or nil }
    end
  end
  local out = { current = read(function() return schedule.current end), records = rows,
    interrupts = read(function() return schedule.interrupt_count end) or 0 }
  local group = read(function() return schedule.group end)
  if type(group) == "string" and group ~= "" then out.group = group end
  if full and out.interrupts > 0 then out.interrupt_list = read(function() return schedule.get_interrupts() end) end
  return out
end

-- One train's row (full: wait conditions and interrupts in its schedule).
function M.train_row(train, full)
  local cars = {}
  local no_fuel, locomotives = true, 0
  local cargo_total = 0
  for i, e in ipairs(train.carriages) do
    cars[i] = car_row(e)
    if e.type == "locomotive" then
      locomotives = locomotives + 1
      if not cars[i].no_fuel then no_fuel = false end
    end
    cargo_total = cargo_total + (cars[i].items or 0)
  end
  local front = train.front_stock
  local row = { id = train.id, state = state_name(train.state), manual = train.manual_mode == true,
    speed = round2(math.abs(train.speed) * 60), position = front and xy(front.position) or nil, cars = cars,
    cargo_items = cargo_total }
  local schedule = schedule_row(train, full)
  if schedule then
    row.schedule = schedule
    local current = schedule.current and schedule.records[schedule.current]
    if current then row.heading_for = { index = schedule.current, station = current.station } end
  end
  row.station = stop_row(read(function() return train.station end))
  local path = read(function() return train.path end)
  if path then
    local total, travelled = read(function() return path.total_distance end), read(function() return path.travelled_distance end)
    row.path = { length = total and round2(total), travelled = travelled and round2(travelled),
      remaining = total and travelled and round2(total - travelled), to = stop_row(read(function() return train.path_end_stop end)) }
  end
  local signal = read(function() return train.signal end)
  if signal and read(function() return signal.valid end) then row.signal = { name = signal.name, position = xy(signal.position) } end
  if locomotives > 0 and no_fuel then row.no_fuel = true end
  if locomotives == 0 then row.no_locomotive = true end
  return row
end

-- The own trains on a surface (the engine's list, never a surface scan).
local function trains_on(surface, force)
  local manager = game.train_manager
  return read(function() return manager.get_trains({ surface = surface, force = force }) end) or {}
end

local function in_area(p, area)
  return p and p.x >= area.left_top.x and p.x <= area.right_bottom.x and p.y >= area.left_top.y and p.y <= area.right_bottom.y
end

-- The train a car at a position belongs to (own, within 3 tiles), or nil.
function M.train_at(surface, force, p)
  local best, best_d
  for _, e in ipairs(surface.find_entities_filtered({ position = p, radius = 3, force = force,
    type = { "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon" }, limit = 8 })) do
    local d = (e.position.x - p.x) ^ 2 + (e.position.y - p.y) ^ 2
    if e.valid and (not best_d or d < best_d) then best, best_d = e, d end
  end
  return best and best.train, best
end

local function point(v) return type(v) == "table" and type(v.x) == "number" and type(v.y) == "number" end

-- train_status {surface?, ids?: [id], at?: {x, y}, area?: {left_top,
-- right_bottom}, limit?, full?}: rows of the own trains asked for (all on
-- the surface by default), lowest id first, at most limit (default 10, at
-- most 32); omitted counts the rest; not_found the ids that name none.
function M.status(params)
  params = type(params) == "table" and params or {}
  local target = surfaces.target(params.surface)
  local surface, force = target.surface, target.force
  local limit = math.max(1, math.min(M.MAX_STATUS, math.floor(tonumber(params.limit) or M.DEFAULT_STATUS)))
  local list, not_found = {}, nil
  if type(params.ids) == "table" and #params.ids > 0 then
    for _, id in ipairs(params.ids) do
      local train = read(function() return game.train_manager.get_train_by_id(id) end)
      local front = train and train.front_stock
      if train and front and front.force.name == force.name and front.surface.index == surface.index then
        list[#list + 1] = train
      else
        not_found = not_found or {}
        not_found[#not_found + 1] = id
      end
    end
  elseif point(params.at) then
    local train = M.train_at(surface, force, params.at)
    if train then list[1] = train else not_found = { params.at } end
  else
    if params.area ~= nil and not (type(params.area) == "table" and point(params.area.left_top) and point(params.area.right_bottom)) then
      error("train_status area must be {left_top, right_bottom}", 0)
    end
    for _, train in ipairs(trains_on(surface, force)) do
      local front = train.front_stock
      local back = train.back_stock
      if not params.area or in_area(front and front.position, params.area) or in_area(back and back.position, params.area) then
        list[#list + 1] = train
      end
    end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  local rows, omitted, hidden = {}, 0, 0
  for _, train in ipairs(list) do
    local front = train.front_stock
    local p = front and front.position
    if not (p and surfaces.charted(force, surface, math.floor(p.x / 32), math.floor(p.y / 32))) then
      hidden = hidden + 1
    elseif #rows < limit then
      rows[#rows + 1] = M.train_row(train, params.full == true)
    else
      omitted = omitted + 1
    end
  end
  return { tick = game.tick, surface = target.ref, trains = rows, omitted = omitted > 0 and omitted or nil,
    uncharted = hidden > 0 and hidden or nil, not_found = not_found }
end

-- --------------------------------------------------------------- history

local function cargo_of(train)
  local sums, total = {}, 0
  for _, e in ipairs(train.carriages) do
    if e.type == "cargo-wagon" then
      for key, count in pairs(items.sum_contents(read(function() return e.get_inventory(defines.inventory.cargo_wagon) end))) do
        sums[key] = (sums[key] or 0) + count
        total = total + count
      end
    end
  end
  local rows = {}
  for key, count in pairs(sums) do rows[#rows + 1] = { key, count } end
  table.sort(rows, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
  local out = {}
  for i = 1, math.min(#rows, CARGO_ROWS) do out[rows[i][1]] = rows[i][2] end
  return out, total
end

local function fluid_of(train)
  local out, any = {}, false
  for _, e in ipairs(train.carriages) do
    if e.type == "fluid-wagon" then
      for name, amount in pairs(read(function() return e.get_fluid_contents() end) or {}) do
        out[name] = (out[name] or 0) + math.floor(amount + 0.5)
        any = true
      end
    end
  end
  return any and out or nil
end

local function push(row)
  local d = data()
  local previous = d.rows[(d.next - 2) % M.HISTORY_ROWS + 1]
  if d.count > 0 and previous and M.STOP_EVENTS[row.event] and previous.tick == row.tick and previous.train == row.train
    and previous.event == row.event then return end
  d.rows[d.next] = row
  d.next = d.next % M.HISTORY_ROWS + 1
  d.count = math.min(d.count + 1, M.HISTORY_ROWS)
  d.last_tick = row.tick
  if M.STOP_EVENTS[row.event] then
    local stops = d.stops
    -- The game may report the same change twice in a tick: once is enough.
    local last = stops.rows[(stops.next - 2) % 8 + 1]
    if last and last.tick == row.tick and last.train == row.train and last.event == row.event then return end
    stops.rows[stops.next] = row
    stops.next = stops.next % 8 + 1
    d.last_stop_tick = row.tick
  end
end
M._push = push

-- on_train_changed_state: arrivals, departures and stops of own trains.
function M.on_state_changed(event)
  local train = event.train
  if not (train and read(function() return train.valid end)) then return end
  local front = train.front_stock
  if not front or read(function() return front.force.name end) ~= own_force_name() then return end
  local ts = defines.train_state
  local new, old = train.state, event.old_state
  local d = data()
  local base = { tick = event.tick or game.tick, train = train.id, position = xy(front.position),
    surface = read(function() return front.surface.name end) }
  local function emit(kind, extra)
    local row = { event = kind }
    for k, v in pairs(base) do row[k] = v end
    for k, v in pairs(extra or {}) do row[k] = v end
    push(row)
  end
  if new == ts.wait_station then
    local stop = stop_row(read(function() return train.station end))
    local cargo, total = cargo_of(train)
    d.at[train.id] = { station = stop and stop.name, tick = base.tick }
    emit("arrived", { station = stop and stop.name, stop = stop and stop.position, cargo = cargo, items = total,
      fluid = fluid_of(train) })
  elseif old == ts.wait_station then
    local was = d.at[train.id]
    d.at[train.id] = nil
    local cargo, total = cargo_of(train)
    emit("departed", { station = was and was.station, stayed_ticks = was and (base.tick - was.tick) or nil,
      cargo = cargo, items = total, fluid = fluid_of(train) })
  end
  if new == ts.no_path then
    local schedule = read(function() return train.get_schedule() end)
    local records = schedule and read(function() return schedule.get_records() end)
    local current = records and records[read(function() return schedule.current end) or 0]
    emit("no_path", { heading_for = current and current.station })
  elseif new == ts.destination_full then
    emit("destination_full", {})
  elseif new == ts.manual_control or new == ts.manual_control_stop then
    if old ~= ts.manual_control and old ~= ts.manual_control_stop then emit("manual", {}) end
  end
end

-- Every FUEL_CHECK_TICKS: own automatic trains standing still with no fuel
-- in any locomotive get one no_fuel row (again only after they had fuel).
function M.on_nth_fuel()
  local d = data()
  local body = companion.get()
  local force = body and body.valid and body.force
  if not force then return end
  local list = read(function() return game.train_manager.get_trains({ force = force }) end) or {}
  local n = #list
  if n == 0 then return end
  d.fuel_cursor = (d.fuel_cursor or 0) % n
  local seen = {}
  for k = 1, math.min(n, M.FUEL_CHECK_TRAINS) do
    local train = list[(d.fuel_cursor + k - 1) % n + 1]
    local id = train.id
    seen[id] = true
    local dry, any = true, false
    if not train.manual_mode and math.abs(train.speed) < 1e-6 then
      for _, loco in ipairs(train.locomotives.front_movers) do
        any = true
        local row = car_row(loco)
        if not row.no_fuel then dry = false end
      end
      for _, loco in ipairs(train.locomotives.back_movers) do
        any = true
        local row = car_row(loco)
        if not row.no_fuel then dry = false end
      end
    else
      dry = false
    end
    if any and dry and train.state ~= defines.train_state.wait_station then
      if not d.fuel[id] then
        d.fuel[id] = true
        local front = train.front_stock
        push({ event = "no_fuel", tick = game.tick, train = id, position = front and xy(front.position),
          surface = front and read(function() return front.surface.name end) })
      end
    else
      d.fuel[id] = nil
    end
  end
  d.fuel_cursor = (d.fuel_cursor + math.min(n, M.FUEL_CHECK_TRAINS)) % n
end

-- The train alerts a player would see, from the force's trains on a
-- surface: train_no_path (state no_path) and train_out_of_fuel (standing in
-- automatic mode with every locomotive dry, as the fuel check last saw it),
-- as factory_status alert rows {type, count, name, position} keyed by type
-- (position and name of the first such train's front car), and the trains
-- read. At most MAX_ALERT_TRAINS trains are read.
M.MAX_ALERT_TRAINS = 64
function M.alerts(surface, force)
  local out = {}
  local list = read(function() return game.train_manager.get_trains({ force = force, surface = surface }) end) or {}
  local d = data()
  local no_path = defines.train_state and defines.train_state.no_path
  local n = math.min(#list, M.MAX_ALERT_TRAINS)
  for i = 1, n do
    local train = list[i]
    local kind
    if no_path ~= nil and read(function() return train.state end) == no_path then kind = "train_no_path"
    elseif d.fuel[train.id] then kind = "train_out_of_fuel" end
    if kind then
      local row = out[kind]
      if not row then
        local front = read(function() return train.front_stock end)
        row = { type = kind, count = 0, name = front and front.name, position = front and xy(front.position) }
        out[kind] = row
      end
      row.count = row.count + 1
    end
  end
  return out, n
end

-- The ring's rows oldest first.
local function rows_oldest_first()
  local d = data()
  local out = {}
  local start = d.count < M.HISTORY_ROWS and 1 or d.next
  for k = 0, d.count - 1 do
    local row = d.rows[(start + k - 1) % M.HISTORY_ROWS + 1]
    if row then out[#out + 1] = row end
  end
  return out
end

-- train_history {train?, station?, limit? (default 20, at most 100),
-- since_tick?}: the matching rows oldest first (the newest limit of them),
-- and laps: per train and station, arrivals, average_lap_ticks (between
-- consecutive arrivals) and average_stay_ticks (arrival to departure),
-- over the rows the ring still holds.
function M.history(params)
  params = type(params) == "table" and params or {}
  local limit = math.max(1, math.min(M.MAX_HISTORY_READ, math.floor(tonumber(params.limit) or 20)))
  local matching = {}
  for _, row in ipairs(rows_oldest_first()) do
    if (params.train == nil or row.train == params.train) and (params.station == nil or row.station == params.station)
      and (params.since_tick == nil or row.tick >= params.since_tick) then
      matching[#matching + 1] = row
    end
  end
  local rows = {}
  for i = math.max(1, #matching - limit + 1), #matching do rows[#rows + 1] = matching[i] end
  -- Laps and stays per (train, station).
  local by, order = {}, {}
  for _, row in ipairs(matching) do
    if row.station and (row.event == "arrived" or row.event == "departed") then
      local key = row.train .. "|" .. row.station
      local acc = by[key]
      if not acc then
        acc = { train = row.train, station = row.station, arrivals = 0, laps = 0, lap_sum = 0, stays = 0, stay_sum = 0 }
        by[key] = acc
        order[#order + 1] = key
      end
      if row.event == "arrived" then
        if acc.last_arrival then acc.laps, acc.lap_sum = acc.laps + 1, acc.lap_sum + (row.tick - acc.last_arrival) end
        acc.arrivals, acc.last_arrival = acc.arrivals + 1, row.tick
      elseif row.stayed_ticks then
        acc.stays, acc.stay_sum = acc.stays + 1, acc.stay_sum + row.stayed_ticks
      end
    end
  end
  local laps = {}
  for _, key in ipairs(order) do
    local acc = by[key]
    laps[#laps + 1] = { train = acc.train, station = acc.station, arrivals = acc.arrivals, last_arrival_tick = acc.last_arrival,
      average_lap_ticks = acc.laps > 0 and math.floor(acc.lap_sum / acc.laps + 0.5) or nil,
      average_stay_ticks = acc.stays > 0 and math.floor(acc.stay_sum / acc.stays + 0.5) or nil }
  end
  return { tick = game.tick, rows = rows, omitted = math.max(0, #matching - #rows), laps = laps,
    kept = data().count, capacity = M.HISTORY_ROWS }
end

-- For event_state: the newest stop event's tick and the last few, oldest first.
function M.event_state()
  local d = storage.trains
  if not (d and d.last_stop_tick) then return nil, nil end
  local rows = {}
  for k = 0, 7 do
    local row = d.stops.rows[(d.stops.next + k - 1) % 8 + 1]
    if row then rows[#rows + 1] = row end
  end
  table.sort(rows, function(a, b) return a.tick < b.tick end)
  return d.last_stop_tick, rows
end

-- --------------------------------------------------------------- schedule

local WAIT_TYPES = {
  time = true, inactivity = true, full = true, not_empty = true, empty = true, item_count = true, fluid_count = true,
  circuit = true, passenger_present = true, passenger_not_present = true, fuel_item_count_all = true,
  fuel_item_count_any = true, fuel_full = true, specific_destination_full = true, specific_destination_not_full = true,
  destination_full_or_no_path = true, at_station = true, not_at_station = true, damage_taken = true,
}
M.WAIT_TYPES = WAIT_TYPES

local function fail(code, detail, extra)
  local outcome = { code = code }
  for k, v in pairs(extra or {}) do outcome[k] = v end
  return { status = "failed", detail = code .. ": " .. detail, outcome = outcome }
end

local function check_waits(list, label)
  if list == nil then return end
  if type(list) ~= "table" or #list > 10 then error(label .. " must be a list of at most 10 wait conditions", 0) end
  for i, w in ipairs(list) do
    if type(w) ~= "table" or not WAIT_TYPES[w.type] then
      error(string.format("%s[%d].type must be one of the train wait conditions (full, empty, item_count, "
        .. "inactivity, time, fuel_item_count_any, ...)", label, i - 1), 0)
    end
    if w.compare_type ~= nil and w.compare_type ~= "and" and w.compare_type ~= "or" then
      error(string.format('%s[%d].compare_type is "and" or "or"', label, i - 1), 0)
    end
  end
end

local function check_records(list, label)
  if type(list) ~= "table" or #list == 0 or #list > 40 then error(label .. " must list 1-40 records", 0) end
  for i, r in ipairs(list) do
    if type(r) ~= "table" or type(r.station) ~= "string" or r.station == "" then
      error(string.format("%s[%d] needs station: a train stop's name", label, i - 1), 0)
    end
    check_waits(r.wait, string.format("%s[%d].wait", label, i - 1))
  end
end

local function validate_schedule(step, label)
  local by_id = type(step.train) == "number"
  if by_id == point(step) then error(label .. " names its train by train (an id) or x, y (one of its cars), not both", 0) end
  if step.records ~= nil then check_records(step.records, label .. " records") end
  if step.interrupts ~= nil then
    if type(step.interrupts) ~= "table" or #step.interrupts > 16 then error(label .. " interrupts must list at most 16", 0) end
    for i, it in ipairs(step.interrupts) do
      local at = string.format("%s interrupts[%d]", label, i - 1)
      if type(it) ~= "table" or type(it.name) ~= "string" or it.name == "" then error(at .. " needs a name", 0) end
      check_waits(it.conditions, at .. ".conditions")
      if it.targets ~= nil then check_records(it.targets, at .. ".targets") end
    end
  end
  if step.mode ~= nil and step.mode ~= "automatic" and step.mode ~= "manual" then
    error(label .. ' mode is "automatic" or "manual"', 0)
  end
  if step.go_to ~= nil and (type(step.go_to) ~= "number" or step.go_to % 1 ~= 0 or step.go_to < 1) then
    error(label .. " go_to is a record number from 1", 0)
  end
  if step.group ~= nil and step.group ~= false and type(step.group) ~= "string" then
    error(label .. " group is a train group's name, or false to leave the group", 0)
  end
  if step.records == nil and step.interrupts == nil and step.mode == nil and step.go_to == nil and step.group == nil then
    error(label .. " needs records, interrupts, group, mode or go_to", 0)
  end
end

-- A wait condition as the game takes it: compare_type and the condition.
local function wait_conditions(list)
  local out = {}
  for i, w in ipairs(list or {}) do
    local row = {}
    for k, v in pairs(w) do row[k] = v end
    out[i] = row
  end
  return out
end

-- Reads back one record and says whether it is as asked: station, and each
-- wait condition's type and compare_type (and fields given, loosely).
local function record_matches(got, want)
  if not got or got.station ~= want.station then return false end
  local waits, back = want.wait or {}, got.wait_conditions or {}
  if #waits ~= #back then return false end
  for i, w in ipairs(waits) do
    if back[i].type ~= w.type then return false end
    if (w.compare_type or "and") ~= (back[i].compare_type or "and") then return false end
    if w.ticks ~= nil and back[i].ticks ~= w.ticks then return false end
  end
  return true
end

local function resolve_train(task, c)
  if task.train then
    local train = read(function() return game.train_manager.get_train_by_id(task.train) end)
    local front = train and train.front_stock
    if not (train and front and front.force.name == c.force.name) then return nil end
    return train
  end
  return (M.train_at(c.surface, c.force, task))
end

local ScheduleRunner = {}
function ScheduleRunner.start(task) companion.require_companion() end
function ScheduleRunner.tick(task)
  local c = companion.get()
  if not c then return { status = "failed", detail = "the companion character is gone" } end
  local train = resolve_train(task, c)
  if not train then
    return fail("NO_TRAIN", task.train and ("no own train has id " .. task.train)
      or string.format("no own rolling stock within 3 tiles of (%.1f, %.1f)", task.x, task.y))
  end
  local schedule = train.get_schedule()
  local changed = {}
  if task.group ~= nil then
    local want = task.group or ""
    if (read(function() return schedule.group end) or "") ~= want then
      local ok = pcall(function() schedule.group = want end)
      if not ok then return fail("SCHEDULE_REJECTED", "the game kept the train's group") end
      changed[#changed + 1] = "group"
    end
  end
  if task.records then
    local before = schedule.get_records() or {}
    local same = #before == #task.records
    for i, r in ipairs(task.records) do same = same and record_matches(before[i], r) end
    if not same then
      schedule.clear_records()
      for _, r in ipairs(task.records) do
        schedule.add_record({ station = r.station, wait_conditions = wait_conditions(r.wait), temporary = r.temporary == true or nil })
      end
      local kept = schedule.get_records() or {}
      local ok = #kept == #task.records
      for i, r in ipairs(task.records) do ok = ok and record_matches(kept[i], r) end
      if not ok then
        schedule.clear_records()
        if #before > 0 then pcall(function() schedule.set_records(before) end) end
        return fail("SCHEDULE_REJECTED", string.format("the game kept %d of the %d records differently from what was "
          .. "asked; the old schedule is back (check the wait conditions)", #kept, #task.records))
      end
      changed[#changed + 1] = "records"
    end
  end
  if task.interrupts then
    schedule.clear_interrupts()
    for _, it in ipairs(task.interrupts) do
      local targets = {}
      for i, r in ipairs(it.targets or {}) do targets[i] = { station = r.station, wait_conditions = wait_conditions(r.wait) } end
      local ok, err = pcall(function()
        schedule.add_interrupt({ name = it.name, conditions = wait_conditions(it.conditions), targets = targets,
          inside_interrupt = it.inside_interrupt == true })
      end)
      if not ok then return fail("SCHEDULE_REJECTED", "the game refused interrupt " .. it.name .. ": " .. tostring(err)) end
    end
    changed[#changed + 1] = "interrupts"
  end
  if task.mode then
    local manual = task.mode == "manual"
    if train.manual_mode ~= manual then
      train.manual_mode = manual
      changed[#changed + 1] = "mode"
    end
  end
  if task.go_to then
    local count = read(function() return schedule.get_record_count() end) or 0
    if task.go_to > count then
      return fail("NO_SUCH_RECORD", string.format("train %d's schedule has %d records; there is no record %d", train.id, count, task.go_to))
    end
    schedule.go_to_station(task.go_to)
    changed[#changed + 1] = "go_to"
  end
  local row = M.train_row(train, true)
  return { status = "done", outcome = { code = #changed > 0 and "SCHEDULE_SET" or "SCHEDULE_UNCHANGED", changed = changed, train = row },
    detail = string.format("train %d: %s; %s, state %s", train.id, #changed > 0 and (table.concat(changed, ", ") .. " set") or "nothing changed",
      row.manual and "manual" or "automatic", row.state) }
end

M.schedule_action = {
  runner = ScheduleRunner,
  make_task = function(step)
    return { train = step.train, x = step.x, y = step.y, records = step.records, interrupts = step.interrupts,
      group = step.group, mode = step.mode, go_to = step.go_to }
  end,
  validate = function(step, index) validate_schedule(step, "queue_plan train_schedule step " .. index) end,
}

-- --------------------------------------------------------------- coupling

local CoupleRunner = {}
function CoupleRunner.start(task)
  companion.require_companion()
  if not point(task) then error("couple_rolling_stock needs x, y: one of the cars", 0) end
end

local function car_at(c, p)
  local best, best_d
  for _, e in ipairs(c.surface.find_entities_filtered({ position = p, radius = 3, force = c.force,
    type = { "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon" }, limit = 8 })) do
    local d = (e.position.x - p.x) ^ 2 + (e.position.y - p.y) ^ 2
    if e.valid and (not best_d or d < best_d) then best, best_d = e, d end
  end
  return best
end

local function trains_of(cars)
  local seen, out = {}, {}
  for _, e in ipairs(cars) do
    local train = e.valid and read(function() return e.train end)
    if train and not seen[train.id] then
      seen[train.id] = true
      local names = {}
      for i, car in ipairs(train.carriages) do names[i] = car.name end
      out[#out + 1] = { id = train.id, cars = names }
    end
  end
  return out
end

function CoupleRunner.tick(task)
  local c = companion.get()
  if not c then return { status = "failed", detail = "the companion character is gone" } end
  local e = task._car
  if not (e and e.valid) then
    e = car_at(c, task)
    if not e then return fail("NO_ROLLING_STOCK", string.format("no own rolling stock within 3 tiles of (%.1f, %.1f)", task.x, task.y)) end
    task._car = e
  end
  local reached = approach.ensure_entity(task, c, e)
  if type(reached) == "table" then return reached end
  if reached ~= "ok" then return nil end
  local sides = task.side == "front" and { "front" } or task.side == "back" and { "back" } or { "front", "back" }
  local neighbours = {}
  for _, side in ipairs(sides) do
    local other = read(function() return e.get_connected_rolling_stock(defines.rail_direction[side]) end)
    if other then neighbours[#neighbours + 1] = other end
  end
  local done = {}
  for _, side in ipairs(sides) do
    local ok, result = pcall(function()
      if task.connect == false then return e.disconnect_rolling_stock(defines.rail_direction[side]) end
      return e.connect_rolling_stock(defines.rail_direction[side])
    end)
    if ok and result then done[#done + 1] = side end
  end
  local cars = { e }
  for _, other in ipairs(neighbours) do cars[#cars + 1] = other end
  local after = trains_of(cars)
  local verb = task.connect == false and "uncoupled" or "coupled"
  if #done == 0 then
    return { status = "done", outcome = { code = task.connect == false and "NOT_COUPLED" or "NOTHING_TO_COUPLE", trains = after },
      detail = string.format("the %s at (%.1f, %.1f): nothing %s on %s (%s)", e.name, e.position.x, e.position.y, verb,
        table.concat(sides, " or "), task.connect == false and "no neighbour coupled there"
          or "no car within coupling distance there, or already coupled") }
  end
  return { status = "done", outcome = { code = task.connect == false and "UNCOUPLED" or "COUPLED", sides = done, trains = after },
    detail = string.format("%s the %s at (%.1f, %.1f) on its %s; trains now %s", verb, e.name, e.position.x, e.position.y,
      table.concat(done, " and "), table.concat((function()
        local parts = {}
        for i, t in ipairs(after) do parts[i] = string.format("%d (%d cars)", t.id, #t.cars) end
        return parts
      end)(), ", ")) }
end

M.couple_action = {
  runner = CoupleRunner,
  make_task = function(step)
    return { x = step.x, y = step.y, connect = step.connect ~= false, side = step.side }
  end,
  validate = function(step, index)
    local label = "queue_plan couple_rolling_stock step " .. index
    if not point(step) then error(label .. " needs x, y: one of the cars", 0) end
    if step.side ~= nil and step.side ~= "front" and step.side ~= "back" and step.side ~= "both" then
      error(label .. ' side is "front", "back" or "both"', 0)
    end
  end,
}

return M
