-- power_history.lua: one sample a second of the busiest networks (bounded
-- by MAX_NETWORKS), a ring of KEEP samples each, a dropped network after
-- its window, and the read: min and average satisfaction, production and
-- demand over a window, with the short samples counted.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end

local surface = { index = 1, name = "nauvis", valid = true }
local body = { valid = true, position = { x = 0, y = 0 }, surface = surface, force = {} }
package.loaded["scripts.companion"] = {}
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
_G.game = { tick = 0 }
_G.storage = { registry = { ready = true, networks = {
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
  and row.short_samples == 10 and row.short_ticks == 600,
  "min and average satisfaction over the window, and the short samples counted")
check(row.demand_w.max == 1800000 and row.demand_w.min == 900000 and row.demand_w.avg == 1050000
  and row.production_w.avg == 900000 and row.production_w.last == 900000,
  "demand and production as min, average, max and last")
local recent = history.read({ window_ticks = 20 * history.SAMPLE_TICKS })
check(recent.networks[1].samples == 20 and recent.networks[1].satisfaction.min == 1,
  "a shorter window reads only its samples")
check(not pcall(history.read, { window_ticks = 10 }) and not pcall(history.read, { window_ticks = history.KEEP * history.SAMPLE_TICKS + 1 }),
  "a window outside one sample to the kept time is refused")

-- The ring keeps KEEP samples; a network gone for that long is dropped.
run_seconds(history.KEEP + 5)
local rec = storage.power_history.networks[1]
check(rec.count == history.KEEP and #rec.ticks == history.KEEP, "the ring keeps at most KEEP samples")
storage.registry.networks[1] = nil
run_seconds(history.KEEP + 1)
check(storage.power_history.networks[1] == nil and #history.read({}).networks == 0, "a vanished network is dropped")

-- At most MAX_NETWORKS networks a pass, the busiest first.
for id = 10, 10 + history.MAX_NETWORKS + 3 do
  storage.registry.networks[id] = { id = id, surface = 1, members = 2, sources = { solar = { count = 1, nameplate_w = id * 1000 } },
    demand_w = 0, starved = 0, accumulators = { count = 0 } }
end
run_seconds(1)
local sampled, smallest = 0, math.huge
for id in pairs(storage.power_history.networks) do sampled = sampled + 1; smallest = math.min(smallest, id) end
check(sampled == history.MAX_NETWORKS and smallest == 14, "at most MAX_NETWORKS networks are sampled, the busiest")

os.exit(failures == 0 and 0 or 1)
