-- power_history: what each electric network did over the last minutes, so
-- a reader needs no polling of its own. Every SAMPLE_TICKS ticks the mod
-- samples up to MAX_NETWORKS networks (those with the most nameplate and
-- demand, from the registry's aggregates): production_w (the native
-- statistics' five-second average, read through one pole), demand_w (the
-- registry's nominal demand of the consumers trying to run) and
-- satisfaction (as factory_status's power rows: 1 while no consumer reads
-- low or no power, else production over demand). Each network keeps its
-- last KEEP samples in a ring of plain numbers; a network not sampled for
-- KEEP samples' time (gone, merged or split) is dropped.
--
-- power_history {window_ticks?, surface?, network_id?}: per network sampled
-- in the window (default and at most KEEP x SAMPLE_TICKS ticks): samples,
-- first_tick, last_tick, satisfaction {min, avg, last}, short_samples (with
-- satisfaction under 1) and short_ticks (their time), production_w and
-- demand_w {min, avg, max, last}, from the samples alone. Cost: a sample is
-- about 3 + one per producer name engine reads a network; a read is pure Lua
-- over at most MAX_NETWORKS x KEEP samples.
local registry = require("scripts.registry")
local map_summary = require("scripts.map_summary")
local surfaces = require("scripts.surfaces")

local M = {}

M.SAMPLE_TICKS = 60
M.KEEP = 600 -- ten minutes of one-second samples
M.MAX_NETWORKS = 16

local function data()
  local h = storage.power_history
  if not h then
    h = { networks = {} }
    storage.power_history = h
  end
  return h
end

local function nameplate(net)
  local total = 0
  for _, source in pairs(net.sources or {}) do total = total + (source.nameplate_w or 0) end
  return total
end

local function push(rec, tick, production, satisfaction, demand)
  local i = rec.next
  rec.ticks[i], rec.production[i], rec.satisfaction[i], rec.demand[i] = tick, production or -1, satisfaction, demand
  rec.next = i % M.KEEP + 1
  rec.count = math.min(rec.count + 1, M.KEEP)
  rec.last_tick = tick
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
      rec = { surface = net.surface, ticks = {}, production = {}, satisfaction = {}, demand = {}, next = 1, count = 0 }
      h.networks[net.id] = rec
    end
    local ok, production, satisfaction = pcall(map_summary.network_sample, net)
    if ok then push(rec, tick, production, satisfaction, math.floor((net.demand_w or 0) + 0.5)) end
  end
  local horizon = tick - M.KEEP * M.SAMPLE_TICKS
  for id, rec in pairs(h.networks) do
    if (rec.last_tick or 0) < horizon then h.networks[id] = nil end
  end
end

function M.on_tick(tick)
  if tick % M.SAMPLE_TICKS == 0 then M.sample(tick) end
end

local function round(v, places)
  local m = 10 ^ (places or 0)
  return math.floor(v * m + 0.5) / m
end

-- A network's samples in the window, summed: nil when none.
local function summary(id, rec, from)
  local n, sat_sum, sat_min, short = 0, 0, nil, 0
  local p_n, p_sum, p_min, p_max = 0, 0, nil, nil
  local d_sum, d_min, d_max = 0, nil, nil
  local first, last, last_i
  for i = 1, rec.count do
    local tick = rec.ticks[i]
    if tick and tick > from then
      n = n + 1
      local s, d, p = rec.satisfaction[i], rec.demand[i], rec.production[i]
      sat_sum = sat_sum + s
      sat_min = sat_min and math.min(sat_min, s) or s
      if s < 1 then short = short + 1 end
      d_sum, d_min, d_max = d_sum + d, d_min and math.min(d_min, d) or d, d_max and math.max(d_max, d) or d
      if p >= 0 then
        p_n, p_sum = p_n + 1, p_sum + p
        p_min, p_max = p_min and math.min(p_min, p) or p, p_max and math.max(p_max, p) or p
      end
      if not first or tick < first then first = tick end
      if not last or tick > last then last, last_i = tick, i end
    end
  end
  if n == 0 then return nil end
  local last_p = rec.production[last_i]
  return { network_id = id, samples = n, first_tick = first, last_tick = last,
    satisfaction = { min = round(sat_min, 3), avg = round(sat_sum / n, 3), last = round(rec.satisfaction[last_i], 3) },
    short_samples = short, short_ticks = short * M.SAMPLE_TICKS,
    production_w = p_n > 0 and { min = round(p_min), avg = round(p_sum / p_n), max = round(p_max),
      last = last_p >= 0 and round(last_p) or nil } or nil,
    demand_w = { min = d_min, avg = round(d_sum / n), max = d_max, last = rec.demand[last_i] } }
end

function M.read(params)
  params = type(params) == "table" and params or {}
  local most = M.KEEP * M.SAMPLE_TICKS
  local window = params.window_ticks == nil and most or tonumber(params.window_ticks)
  if not window or window < M.SAMPLE_TICKS or window > most or window % 1 ~= 0 then
    error(string.format("power_history window_ticks must be a whole number from %d to %d", M.SAMPLE_TICKS, most), 0)
  end
  local target = surfaces.target(params.surface)
  local index = target.surface.index
  local from = game.tick - window
  local rows = {}
  for id, rec in pairs(data().networks) do
    if rec.surface == index and (params.network_id == nil or params.network_id == id) then
      local row = summary(id, rec, from)
      if row then rows[#rows + 1] = row end
    end
  end
  table.sort(rows, function(a, b)
    if a.satisfaction.min ~= b.satisfaction.min then return a.satisfaction.min < b.satisfaction.min end
    return a.network_id < b.network_id
  end)
  return { tick = game.tick, surface = target.ref, window_ticks = window, sample_ticks = M.SAMPLE_TICKS,
    max_networks = M.MAX_NETWORKS, registry_ready = registry.ready(), networks = rows }
end

return M
