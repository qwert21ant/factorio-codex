-- power_history.lua: one sample a second of the busiest networks (bounded
-- by MAX_NETWORKS), a ring of KEEP samples and a ring of MINUTES minute rows
-- each, and the read: min and average satisfaction, production and demand
-- over a window or since a tick, with the short samples counted, from the
-- second samples and the minute rows before them without counting a sample
-- twice. A network loses its second samples after ten minutes unsampled and
-- is dropped after the minute horizon; at most MAX_KEPT are kept. A save
-- from before the minute rows keeps its second samples.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end

local surface = { index = 1, name = "nauvis", valid = true }
local body = { valid = true, position = { x = 0, y = 0 }, surface = surface, force = {} }
package.loaded["scripts.companion"] = {}
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
_G.game = { tick = 0 }
-- As state.init leaves it in a new game.
_G.storage = { power_history = { networks = {}, started_tick = 0 }, registry = { ready = true, networks = {
  [1] = { id = 1, surface = 1, members = 8, sources = { steam = { count = 2, nameplate_w = 1800000 } }, demand_w = 900000, starved = 0,
    accumulators = { count = 0 } },
  [2] = { id = 2, surface = 1, members = 1, sources = {}, demand_w = 0, starved = 0, accumulators = { count = 0 } },
} } }
-- The production each network's statistics would give, by network.
local produced = { [1] = 900000 }
package.loaded["scripts.map_summary"] = { network_sample = function(net)
  local p = produced[net.id]
  local satisfaction = net.starved == 0 and 1 or math.min(1, (p or 0) / net.demand_w)
  return p, satisfaction, 4
end }

local history = require("scripts.power_history")
local function run_seconds(n, change)
  for _ = 1, n do
    game.tick = game.tick + history.SAMPLE_TICKS
    if change then change() end
    history.on_tick(game.tick)
  end
end

run_seconds(30)
-- Then 10 s short of power: demand above production.
local net = storage.registry.networks[1]
net.starved, net.demand_w = 3, 1800000
run_seconds(10)
net.starved, net.demand_w = 0, 900000
run_seconds(20)

local all = history.read({})
local row = all.networks[1]
check(#all.networks == 1 and row.network_id == 1 and row.samples == 60 and all.window_ticks == history.KEEP * history.SAMPLE_TICKS,
  "only networks with nameplate or demand are sampled, once a second")
check(row.satisfaction.min == 0.5 and row.satisfaction.last == 1 and row.satisfaction.avg == 0.917
  and row.short_samples == 10 and row.short_ticks == 600 and row.resolution == "second",
  "min and average satisfaction over the window, and the short samples counted, from second samples")
check(row.demand_w.max == 1800000 and row.demand_w.min == 900000 and row.demand_w.avg == 1050000
  and row.production_w.avg == 900000 and row.production_w.last == 900000,
  "demand and production as min, average, max and last")
check(all.covered_from_tick == 0 and all.beyond_history == nil and all.since_tick == nil and all.minute_ticks == 3600,
  "a window from before the game's start misses nothing")
local recent = history.read({ window_ticks = 20 * history.SAMPLE_TICKS })
check(recent.networks[1].samples == 20 and recent.networks[1].satisfaction.min == 1,
  "a shorter window reads only its samples")
check(not pcall(history.read, { window_ticks = 10 }) and not pcall(history.read, { window_ticks = history.HORIZON_TICKS + 1 })
  and pcall(history.read, { window_ticks = history.HORIZON_TICKS }),
  "a window outside one sample to the minute horizon is refused")
local since = history.read({ since_tick = 31 * history.SAMPLE_TICKS })
check(since.since_tick == 1860 and since.window_ticks == game.tick - 1860 and since.networks[1].samples == 30
  and since.networks[1].satisfaction.min == 0.5 and since.networks[1].short_samples == 10,
  "since_tick reads from that tick on, the sample at it included")
local ok_both, both_err = pcall(history.read, { since_tick = 60, window_ticks = 600 })
local ok_future, future_err = pcall(history.read, { since_tick = game.tick + 1 })
check(not ok_both and both_err:match("not both") and not ok_future and future_err:match("future")
  and not pcall(history.read, { since_tick = 1.5 }) and #history.read({ since_tick = game.tick }).networks == 1,
  "since_tick refuses window_ticks with it, the future and a fraction; now reads the sample now")

-- The rings keep KEEP samples and MINUTES minute rows.
run_seconds(history.KEEP + 5)
local rec = storage.power_history.networks[1]
check(rec.count == history.KEEP and #rec.ticks == history.KEEP and rec.minutes.count == 12,
  "the second ring keeps at most KEEP samples; each minute is one row")

-- A long run with varying power: the read over any window equals a pass
-- over every sample in it.
_G.storage = { registry = storage.registry, power_history = { networks = {}, started_tick = 0 } }
storage.registry.networks = { [1] = net }
game.tick = 0
local samples = {}
local function varying()
  local t = game.tick / history.SAMPLE_TICKS
  net.demand_w = 900000 + (t * 7919 % 13) * 50000
  net.starved = (t % 97 < 9 or (t > 2000 and t < 2100)) and 2 or 0
  produced[1] = t % 211 == 5 and nil or 800000 + (t * 104729 % 17) * 10000
  local p = produced[1]
  samples[#samples + 1] = { tick = game.tick, s = net.starved == 0 and 1 or math.min(1, (p or 0) / net.demand_w), p = p,
    d = math.floor(net.demand_w + 0.5) }
end
run_seconds(3 * 3600 + 25, varying) -- three hours and 25 s
local function reference(since)
  local n, sat_sum, sat_min, short, p_min, p_max, p_sum, p_n, d_min, d_max, d_sum, first = 0, 0, 2, 0, math.huge, -1, 0, 0, math.huge, -1, 0
  for _, s in ipairs(samples) do
    if s.tick >= since then
      n, sat_sum, sat_min = n + 1, sat_sum + s.s, math.min(sat_min, s.s)
      if s.s < 1 then short = short + 1 end
      if s.p then p_n, p_sum, p_min, p_max = p_n + 1, p_sum + s.p, math.min(p_min, s.p), math.max(p_max, s.p) end
      d_min, d_max, d_sum = math.min(d_min, s.d), math.max(d_max, s.d), d_sum + s.d
      first = first or s.tick
    end
  end
  local function round(v, places) local m = 10 ^ (places or 0); return math.floor(v * m + 0.5) / m end
  return { samples = n, first_tick = first, min = round(sat_min, 3), avg = round(sat_sum / n, 3), short = short,
    p_min = p_min, p_max = p_max, p_avg = round(p_sum / p_n), d_min = d_min, d_max = d_max, d_avg = round(d_sum / n) }
end
local function same(read, want)
  return read and read.samples == want.samples and read.first_tick == want.first_tick and read.satisfaction.min == want.min
    and read.satisfaction.avg == want.avg and read.short_samples == want.short and read.short_ticks == want.short * 60
    and read.production_w.min == want.p_min and read.production_w.max == want.p_max and read.production_w.avg == want.p_avg
    and read.demand_w.min == want.d_min and read.demand_w.max == want.d_max and read.demand_w.avg == want.d_avg
end
local exact, resolutions = true, {}
-- Whole minutes back, within and beyond the second ring.
for _, minutes in ipairs({ 1, 5, 9, 10, 11, 12, 30, 61, 150, 180 }) do
  local start = game.tick - game.tick % 3600 - (minutes - 1) * 3600
  local read = history.read({ since_tick = start }).networks[1]
  if not same(read, reference(start)) then exact = false; print("  differs since " .. start) end
  resolutions[minutes] = read and read.resolution
end
check(exact, "a read since a minute boundary equals a pass over every sample since then, without double counting")
check(resolutions[1] == "second" and resolutions[9] == "second" and resolutions[11] == "mixed" and resolutions[180] == "mixed",
  "second samples while the ring covers the window, minute rows before it: mixed")
local window = history.read({ window_ticks = 7200 }).networks[1]
check(same(window, reference(game.tick - 7200 + 1)) and window.resolution == "second", "a window within the second ring is read at the second")
-- A start inside a minute: that minute's row counts whole.
local start = game.tick - 40 * 3600 - 1234
local inside, want = history.read({ since_tick = start }).networks[1], reference(start)
check(inside.samples >= want.samples and inside.samples < want.samples + 60 and inside.first_tick <= start
  and inside.first_tick > start - 3600 and inside.satisfaction.min <= want.min,
  "a start inside a minute counts that minute's row whole, and first_tick says so")
local long = history.read({ window_ticks = history.HORIZON_TICKS })
check(same(long.networks[1], reference(0)) and long.beyond_history == nil and long.networks[1].samples == #samples
  and long.networks[1].last_tick == game.tick,
  "the whole horizon reads every sample of the run")

-- Past the horizon: minute rows stay bounded, an old since_tick reads what
-- is kept and says where it starts.
run_seconds(4 * 3600, varying)
local m = storage.power_history.networks[1].minutes
check(m.count == history.MINUTES and #m.first == history.MINUTES, "the minute ring keeps at most MINUTES rows")
local old = history.read({ since_tick = 0 })
check(old.beyond_history == true and old.covered_from_tick == game.tick - history.HORIZON_TICKS
  and old.networks[1].first_tick >= old.covered_from_tick - 3600 and old.networks[1].samples <= history.MINUTES * 60
  and old.networks[1].resolution == "mixed",
  "a since_tick before the kept history reads what is kept, with covered_from_tick and beyond_history")

-- A network no longer sampled loses its second samples after ten minutes,
-- keeps its minute rows, and is dropped after the horizon.
storage.registry.networks[1] = nil
run_seconds(history.KEEP + 1)
rec = storage.power_history.networks[1]
check(rec and rec.count == 0 and next(rec.ticks) == nil and rec.minutes.count == history.MINUTES,
  "a network unsampled for ten minutes keeps only its minute rows")
local gone = history.read({ window_ticks = 3600 * 30 })
check(#history.read({}).networks == 0 and gone.networks[1].resolution == "minute"
  and gone.networks[1].last_tick == game.tick - (history.KEEP + 1) * 60 and gone.networks[1].satisfaction.last ~= nil,
  "a longer window still reads it from minute rows, its last values kept")
run_seconds(history.MINUTES * 60 - history.KEEP)
check(storage.power_history.networks[1] == nil, "a network unsampled for the minute horizon is dropped")

-- At most MAX_NETWORKS networks a pass, the busiest first; at most MAX_KEPT kept.
for id = 10, 10 + history.MAX_NETWORKS + 3 do
  storage.registry.networks[id] = { id = id, surface = 1, members = 2, sources = { solar = { count = 1, nameplate_w = id * 1000 } },
    demand_w = 0, starved = 0, accumulators = { count = 0 } }
end
run_seconds(1)
local sampled, smallest = 0, math.huge
for id in pairs(storage.power_history.networks) do sampled = sampled + 1; smallest = math.min(smallest, id) end
check(sampled == history.MAX_NETWORKS and smallest == 14, "at most MAX_NETWORKS networks are sampled, the busiest")
-- New networks replace the busiest ones (a merge gives a new id): the old
-- ones stay readable up to MAX_KEPT, the ones sampled longest ago dropped.
for wave = 1, 3 do
  storage.registry.networks = {}
  for id = 100 * wave, 100 * wave + history.MAX_NETWORKS - 1 do
    storage.registry.networks[id] = { id = id, surface = 1, members = 2, sources = { solar = { count = 1, nameplate_w = 1000 } },
      demand_w = 0, starved = 0, accumulators = { count = 0 } }
  end
  run_seconds(1)
end
local kept, has_first_wave, has_last = 0, false, false
for id in pairs(storage.power_history.networks) do
  kept = kept + 1
  if id < 100 or (id >= 100 and id < 200) then has_first_wave = true end
  if id >= 300 then has_last = true end
end
check(kept == history.MAX_KEPT and not has_first_wave and has_last, "at most MAX_KEPT networks are kept, the ones sampled longest ago dropped")

-- A save from before the minute rows: state.init gives each record an empty
-- minute ring and its last values; the read keeps its second samples.
local old_rec = { surface = 1, ticks = {}, production = {}, satisfaction = {}, demand = {}, next = 1, count = 0 }
for t = 1, history.KEEP + 30 do
  local i = old_rec.next
  old_rec.ticks[i], old_rec.production[i], old_rec.satisfaction[i], old_rec.demand[i] = 900000 + t * 60, 500000, t == 300 and 0.25 or 1, 600000
  old_rec.next, old_rec.count = i % history.KEEP + 1, math.min(old_rec.count + 1, history.KEEP)
  old_rec.last_tick = 900000 + t * 60
end
game.tick = old_rec.last_tick
_G.storage = { power_history = { networks = { [7] = old_rec } } }
require("scripts.state").init()
-- The test's registry: a rebuilt one is not ready before its scan.
storage.registry = { ready = true, networks = {
  [7] = { id = 7, surface = 1, members = 3, sources = { steam = { count = 1, nameplate_w = 900000 } }, demand_w = 600000, starved = 0,
    accumulators = { count = 0 } } } }
produced[7] = 500000
local up = storage.power_history
local fields_ok = true
for _, field in ipairs(history.MINUTE_FIELDS) do fields_ok = fields_ok and type(old_rec.minutes[field]) == "table" end
check(fields_ok and old_rec.minutes.count == 0 and old_rec.last_satisfaction == 1 and old_rec.last_demand == 600000
  and up.started_tick == 900000 + 31 * 60,
  "an old record gains an empty minute ring and its last values; the history starts at its oldest second sample")
local before = history.read({ since_tick = 0 })
check(before.networks[1].samples == history.KEEP and before.networks[1].satisfaction.min == 0.25
  and before.networks[1].resolution == "second" and before.beyond_history == true and before.covered_from_tick == up.started_tick,
  "an upgraded save reads its second samples at once")
run_seconds(history.KEEP + 120)
local after = history.read({ window_ticks = history.HORIZON_TICKS })
check(after.networks[1].resolution == "mixed" and after.networks[1].samples >= history.KEEP + 120
  and after.networks[1].samples <= history.KEEP + 120 + 60 and old_rec.minutes.count >= 11,
  "after the upgrade it keeps minute rows; what the second ring lost before them is not invented")

os.exit(failures == 0 and 0 or 1)
