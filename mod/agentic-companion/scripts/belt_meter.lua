-- Counts new stack IDs on a transport line, whose engine-defined segment
-- may span several tiles. Up to four independent read-only measurements.
local surfaces = require("scripts.surfaces")
local M = {}
local function state()
  storage.belt_meter = storage.belt_meter or {next_id=1, runs={}}
  return storage.belt_meter
end

local function sample(run, baseline)
  for lane = 1, 2 do
    local line = run.entity.get_transport_line(lane)
    if #line > 1024 then
      run.error = "transport segment exceeds the sample budget"
      return
    end
    local current = {}
    local counts = run.counts[lane]
    for _, row in ipairs(line.get_detailed_contents()) do
      current[row.unique_id] = true
      if not baseline and not run.present[lane][row.unique_id] then
        local name = row.stack.name
        counts[name] = (counts[name] or 0) + row.stack.count
      end
    end
    run.present[lane] = current
  end
end

local function report(id, run)
  local elapsed = (run.finished or game.tick) - run.start
  local rates = {{}, {}}
  if elapsed > 0 then
    for lane = 1, 2 do
      for name, count in pairs(run.counts[lane]) do
        rates[lane][name] = count * 3600 / elapsed
      end
    end
  end
  return {measurement_id=id, left_per_minute=rates[1], right_per_minute=rates[2], status=run.error and "failed" or run.finished and "completed" or "running",
    error=run.error, start_tick=run.start, end_tick=run.finished, due_tick=run.due,
    left=run.counts[1], right=run.counts[2], scope="arrivals_on_transport_segment"}
end

function M.start(p)
  local duration = p.duration_ticks
  if type(duration) ~= "number" or duration ~= math.floor(duration) or duration < 2 or duration > 7200 then
    error("duration_ticks must be 2..7200")
  end
  local target = surfaces.target(p.surface)
  local pos = {x=p.x,y=p.y}
  if not surfaces.charted(target.force,target.surface,math.floor(p.x/32),math.floor(p.y/32)) then error("uncharted") end
  local entity = target.surface.find_entity("transport-belt", pos)
  if not entity then
    entity = target.surface.find_entities_filtered{position=pos,type="transport-belt",force=target.force,limit=1}[1]
  end
  if not entity or entity.force ~= target.force then error("expected own transport belt") end
  local meter, active = state(), 0
  for _, run in pairs(meter.runs) do if not run.finished then active = active+1 end end
  if active >= 4 then error("four belt measurements already active") end
  local id = meter.next_id
  meter.next_id = id+1
  local run = {entity=entity,start=game.tick,due=game.tick+duration,counts={{},{}},present={{},{}}}
  meter.runs[id] = run
  sample(run,true)
  if run.error then run.finished=game.tick end
  return report(id,run)
end

function M.tick(tick)
  local meter=storage.belt_meter
  if not meter then return end
  for id, run in pairs(meter.runs) do
    if not run.finished and (tick%2 == 0 or tick>=run.due) then
      if run.entity.valid then sample(run,false) else run.error="belt removed" end
      if run.error or tick>=run.due then run.finished=tick; run.entity=nil; run.present=nil end
    elseif run.finished and tick-run.finished>18000 then meter.runs[id]=nil end
  end
end

function M.result(p)
  local run=state().runs[p.measurement_id]
  if not run then error("unknown or expired measurement") end
  return report(p.measurement_id,run)
end
return M
