-- power_history: what each electric network did over the last hours, so a
-- reader needs no polling of its own. Every SAMPLE_TICKS ticks the mod
-- samples up to MAX_NETWORKS networks (those with the most nameplate and
-- demand, from the registry's aggregates): production_w (the native
-- statistics' five-second average, read through one pole), demand_w (the
-- registry's nominal demand of the consumers trying to run) and
-- satisfaction (as factory_status's power rows: 1 while no consumer reads
-- low or no power, else production over demand).
--
-- Each network keeps two rings of plain numbers in parallel arrays: its
-- last KEEP one-second samples (ten minutes), and MINUTES minute rows (six
-- hours). A sample goes into both: the minute row of its game minute (ticks
-- t - t % MINUTE_TICKS on) is a set of running accumulators (first and last
-- tick, samples, satisfaction min and sum, short samples, production count,
-- min, sum and max over readable samples, demand min, sum and max), so a
-- roll-up is O(1) and never a pass over the samples. A network not sampled
-- for ten minutes loses its second samples (its minute rows hold them); one
-- not sampled for the whole minute horizon is dropped, and at most
-- MAX_KEPT networks are kept, the ones sampled longest ago dropped first.
-- History is per network id: when networks merge or split, the game gives
-- the result a network id of its own, whose history starts at its first
-- sample, and the old ids stay readable until they are dropped.
--
-- power_history {window_ticks? | since_tick?, surface?, network_id?}: per
-- network sampled in the window (window_ticks, default ten minutes, at most
-- the minute horizon; or since_tick, from that tick to now) its samples
-- (one-second samples counted), first_tick, last_tick, satisfaction {min,
-- avg, last}, short_samples (with satisfaction under 1) and short_ticks
-- (their time), production_w and demand_w {min, avg, max, last}, and
-- resolution: second when the network's second samples cover the window,
-- else minute rows for the part before them (mixed, or minute alone). A
-- minute row counts whole, so the oldest one may start up to a minute
-- before the window (first_tick says where); no sample is counted twice.
-- covered_from_tick is where the kept history lets the answer start, with
-- beyond_history when the window reaches further back. Cost: a sample is
-- about 3 + one per producer name engine reads a network; a read is pure
-- Lua over at most MAX_KEPT x (KEEP + MINUTES) rows, newest first, stopping
-- at the window's start.
local registry = require("scripts.registry")
local map_summary = require("scripts.map_summary")
local surfaces = require("scripts.surfaces")

local M = {}

M.SAMPLE_TICKS = 60
M.KEEP = 600 -- ten minutes of one-second samples
M.MINUTE_TICKS = 3600
M.MINUTES = 360 -- six hours of minute rows
M.HORIZON_TICKS = M.MINUTES * M.MINUTE_TICKS
M.MAX_NETWORKS = 16
M.MAX_KEPT = 2 * M.MAX_NETWORKS

-- The minute ring's columns, all plain numbers.
M.MINUTE_FIELDS = { "first", "last", "n", "sat_min", "sat_sum", "short", "p_n", "p_min", "p_sum", "p_max",
  "d_min", "d_sum", "d_max" }

function M.new_minutes()
  local m = { head = 0, count = 0 }
  for _, field in ipairs(M.MINUTE_FIELDS) do m[field] = {} end
  return m
end

local function data()
  local h = storage.power_history
  if not h then
    h = { networks = {}, started_tick = game.tick }
    storage.power_history = h
  end
  return h
end

local function nameplate(net)
  local total = 0
  for _, source in pairs(net.sources or {}) do total = total + (source.nameplate_w or 0) end
  return total
end

-- One sample into the second ring and its minute row, opening a new row
-- when the sample starts a later minute.
local function push(rec, tick, production, satisfaction, demand)
  production = production or -1
  local i = rec.next
  rec.ticks[i], rec.production[i], rec.satisfaction[i], rec.demand[i] = tick, production, satisfaction, demand
  rec.next = i % M.KEEP + 1
  rec.count = math.min(rec.count + 1, M.KEEP)
  rec.last_tick, rec.last_production, rec.last_satisfaction, rec.last_demand = tick, production, satisfaction, demand
  local m = rec.minutes
  local short = satisfaction < 1 and 1 or 0
  local r = m.head
  if r == 0 or m.first[r] < tick - tick % M.MINUTE_TICKS then
    r = r % M.MINUTES + 1
    m.head, m.count = r, math.min(m.count + 1, M.MINUTES)
    m.first[r], m.last[r], m.n[r] = tick, tick, 1
    m.sat_min[r], m.sat_sum[r], m.short[r] = satisfaction, satisfaction, short
    m.d_min[r], m.d_sum[r], m.d_max[r] = demand, demand, demand
    if production >= 0 then
      m.p_n[r], m.p_min[r], m.p_sum[r], m.p_max[r] = 1, production, production, production
    else
      m.p_n[r], m.p_min[r], m.p_sum[r], m.p_max[r] = 0, 0, 0, 0
    end
    return
  end
  m.last[r], m.n[r] = tick, m.n[r] + 1
  m.sat_min[r], m.sat_sum[r], m.short[r] = math.min(m.sat_min[r], satisfaction), m.sat_sum[r] + satisfaction, m.short[r] + short
  m.d_min[r], m.d_sum[r], m.d_max[r] = math.min(m.d_min[r], demand), m.d_sum[r] + demand, math.max(m.d_max[r], demand)
  if production >= 0 then
    if m.p_n[r] == 0 then
      m.p_n[r], m.p_min[r], m.p_sum[r], m.p_max[r] = 1, production, production, production
    else
      m.p_n[r], m.p_min[r] = m.p_n[r] + 1, math.min(m.p_min[r], production)
      m.p_sum[r], m.p_max[r] = m.p_sum[r] + production, math.max(m.p_max[r], production)
    end
  end
end

local function new_record(surface)
  return { surface = surface, ticks = {}, production = {}, satisfaction = {}, demand = {}, next = 1, count = 0,
    minutes = M.new_minutes() }
end

-- Old networks: second samples go after ten minutes unsampled, the record
-- after the minute horizon, and the ones sampled longest ago past MAX_KEPT.
local function prune(h, tick)
  local fine_horizon, horizon = tick - M.KEEP * M.SAMPLE_TICKS, tick - M.HORIZON_TICKS
  local kept = 0
  for id, rec in pairs(h.networks) do
    local last = rec.last_tick or 0
    if last < horizon then
      h.networks[id] = nil
    else
      kept = kept + 1
      if last < fine_horizon and rec.count > 0 then
        rec.ticks, rec.production, rec.satisfaction, rec.demand, rec.next, rec.count = {}, {}, {}, {}, 1, 0
      end
    end
  end
  while kept > M.MAX_KEPT do
    local oldest_id, oldest
    for id, rec in pairs(h.networks) do
      local last = rec.last_tick or 0
      if not oldest or last < oldest or (last == oldest and id < oldest_id) then oldest_id, oldest = id, last end
    end
    h.networks[oldest_id] = nil
    kept = kept - 1
  end
end

-- One pass: the busiest networks of every surface.
function M.sample(tick)
  if not registry.ready() then return end
  local h = data()
  local nets = {}
  for _, list in pairs(registry.networks_by_surface()) do
    for _, net in ipairs(list) do
      local weight = nameplate(net) + (net.demand_w or 0)
      if weight > 0 then nets[#nets + 1] = { net = net, weight = weight } end
    end
  end
  table.sort(nets, function(a, b)
    if a.weight ~= b.weight then return a.weight > b.weight end
    return a.net.id < b.net.id
  end)
  for i = 1, math.min(#nets, M.MAX_NETWORKS) do
    local net = nets[i].net
    local rec = h.networks[net.id]
    if not rec or rec.surface ~= net.surface then
      rec = new_record(net.surface)
      h.networks[net.id] = rec
    end
    local ok, production, satisfaction = pcall(map_summary.network_sample, net)
    if ok then push(rec, tick, production, satisfaction, math.floor((net.demand_w or 0) + 0.5)) end
  end
  prune(h, tick)
end

function M.on_tick(tick)
  if tick % M.SAMPLE_TICKS == 0 then M.sample(tick) end
end

local function round(v, places)
  local m = 10 ^ (places or 0)
  return math.floor(v * m + 0.5) / m
end

-- A network's samples after tick `from`, summed: second samples where the
-- ring holds them, minute rows before that; nil when none.
local function summary(id, rec, from)
  local n, sat_sum, sat_min, short = 0, 0, nil, 0
  local p_n, p_sum, p_min, p_max = 0, 0, nil, nil
  local d_sum, d_min, d_max = 0, nil, nil
  local first, rows, seconds = nil, 0, 0
  -- The oldest second sample: every sample from it on is in the ring.
  local fine_start = rec.count > 0 and rec.ticks[rec.count < M.KEEP and 1 or rec.next] or nil
  local m = rec.minutes
  local cut = from
  local oldest_row = m.count > 0 and (m.head - m.count) % M.MINUTES + 1 or nil
  if oldest_row and (not fine_start or (from + 1 < fine_start and m.first[oldest_row] < fine_start)) then
    -- Samples before the ring come from minute rows: those of minutes before
    -- the first minute boundary at or after fine_start; the ring gives the rest.
    local boundary = fine_start and fine_start + (-fine_start) % M.MINUTE_TICKS or math.huge
    for k = 0, m.count - 1 do
      local r = (m.head - 1 - k) % M.MINUTES + 1
      if m.last[r] <= from then break end
      if m.first[r] < boundary then
        rows = rows + 1
        local rn = m.n[r]
        n, sat_sum, short = n + rn, sat_sum + m.sat_sum[r], short + m.short[r]
        sat_min = sat_min and math.min(sat_min, m.sat_min[r]) or m.sat_min[r]
        d_sum, d_min, d_max = d_sum + m.d_sum[r], d_min and math.min(d_min, m.d_min[r]) or m.d_min[r],
          d_max and math.max(d_max, m.d_max[r]) or m.d_max[r]
        if m.p_n[r] > 0 then
          p_n, p_sum = p_n + m.p_n[r], p_sum + m.p_sum[r]
          p_min, p_max = p_min and math.min(p_min, m.p_min[r]) or m.p_min[r], p_max and math.max(p_max, m.p_max[r]) or m.p_max[r]
        end
        first = m.first[r]
      end
    end
    cut = math.max(from, boundary - 1)
  end
  -- Second samples after cut, newest first.
  for k = 0, rec.count - 1 do
    local i = (rec.next - 2 - k) % M.KEEP + 1
    local tick = rec.ticks[i]
    if not tick or tick <= cut then break end
    seconds = seconds + 1
    local s, d, p = rec.satisfaction[i], rec.demand[i], rec.production[i]
    n, sat_sum = n + 1, sat_sum + s
    sat_min = sat_min and math.min(sat_min, s) or s
    if s < 1 then short = short + 1 end
    d_sum, d_min, d_max = d_sum + d, d_min and math.min(d_min, d) or d, d_max and math.max(d_max, d) or d
    if p >= 0 then
      p_n, p_sum = p_n + 1, p_sum + p
      p_min, p_max = p_min and math.min(p_min, p) or p, p_max and math.max(p_max, p) or p
    end
    if not first or tick < first then first = tick end
  end
  if n == 0 then return nil end
  local last_p = rec.last_production
  return { network_id = id, samples = n, first_tick = first, last_tick = rec.last_tick,
    resolution = rows == 0 and "second" or seconds == 0 and "minute" or "mixed",
    satisfaction = { min = round(sat_min, 3), avg = round(sat_sum / n, 3), last = round(rec.last_satisfaction, 3) },
    short_samples = short, short_ticks = short * M.SAMPLE_TICKS,
    production_w = p_n > 0 and { min = round(p_min), avg = round(p_sum / p_n), max = round(p_max),
      last = last_p >= 0 and round(last_p) or nil } or nil,
    demand_w = { min = d_min, avg = round(d_sum / n), max = d_max, last = rec.last_demand } }
end

function M.read(params)
  params = type(params) == "table" and params or {}
  local now = game.tick
  local from, window
  if params.since_tick ~= nil then
    if params.window_ticks ~= nil then error("power_history takes window_ticks or since_tick, not both", 0) end
    local since = tonumber(params.since_tick)
    if not since or since < 0 or since % 1 ~= 0 then error("power_history since_tick must be a whole tick", 0) end
    if since > now then error(string.format("power_history since_tick %d is in the future (tick %d)", since, now), 0) end
    from, window = since - 1, now - since
  else
    window = params.window_ticks == nil and M.KEEP * M.SAMPLE_TICKS or tonumber(params.window_ticks)
    if not window or window < M.SAMPLE_TICKS or window > M.HORIZON_TICKS or window % 1 ~= 0 then
      error(string.format("power_history window_ticks must be a whole number from %d to %d", M.SAMPLE_TICKS, M.HORIZON_TICKS), 0)
    end
    from = now - window
  end
  local h = data()
  local target = surfaces.target(params.surface)
  local index = target.surface.index
  -- The oldest tick the kept history reaches: the minute horizon, or when
  -- this save started keeping it (a window from before tick 0 misses nothing).
  local kept_from = math.max(now - M.HORIZON_TICKS, h.started_tick or 0)
  local rows = {}
  for id, rec in pairs(h.networks) do
    if rec.surface == index and (params.network_id == nil or params.network_id == id) then
      local row = summary(id, rec, math.max(from, kept_from - 1))
      if row then rows[#rows + 1] = row end
    end
  end
  table.sort(rows, function(a, b)
    if a.satisfaction.min ~= b.satisfaction.min then return a.satisfaction.min < b.satisfaction.min end
    return a.network_id < b.network_id
  end)
  return { tick = now, surface = target.ref, window_ticks = window, since_tick = params.since_tick ~= nil and from + 1 or nil,
    covered_from_tick = math.max(from + 1, kept_from), beyond_history = math.max(from + 1, 0) < kept_from or nil,
    sample_ticks = M.SAMPLE_TICKS, minute_ticks = M.MINUTE_TICKS, max_networks = M.MAX_NETWORKS,
    registry_ready = registry.ready(), networks = rows }
end

return M
