-- wire_poles {from, to, remove?}: the body strings a copper wire between two
-- own electric poles that stand, or takes one down (remove), as a player
-- does with the copper wire tool: it walks within reach of the first pole,
-- then of the second, and joins (or parts) their copper connectors. Wires
-- join poles already on one network too: a second path between them. In
-- Factorio 2.0 wires are free: no item is taken or given. The wire must be
-- within both poles' wire reach (LuaWireConnector.can_wire_reach), which is
-- the shorter of their maximum wire distances.
-- Result outcome: {code, from, to: {name, position, network}, distance,
-- max_wire_distance, from_wires, to_wires (copper wires each pole has
-- after)}. code WIRED or UNWIRED; ALREADY_WIRED or NOT_WIRED when there was
-- nothing to do (repeating it changes nothing). Failures: NO_POLE (no own
-- pole there), SAME_POLE, WIRE_TOO_LONG, WIRE_REFUSED (the game kept them
-- apart), SURFACE_MISMATCH.
local companion = require("scripts.companion")
local approach = require("scripts.actions.approach")

local M = {}

local function read(fn)
  local ok, value = pcall(fn)
  if ok then return value end
end

local function point(value)
  return type(value) == "table" and type(value.x) == "number" and type(value.y) == "number"
end

local function round1(v) return math.floor(v * 10 + 0.5) / 10 end

local function validate(step, label)
  if not point(step.from) then error(label .. " needs from {x, y}: the first pole", 0) end
  if not point(step.to) then error(label .. " needs to {x, y}: the second pole", 0) end
  if step.remove ~= nil and type(step.remove) ~= "boolean" then error(label .. " remove must be true or false", 0) end
end

local function failed(code, detail, extra)
  local outcome = { code = code }
  for k, v in pairs(extra or {}) do outcome[k] = v end
  return { status = "failed", detail = code .. ": " .. detail, outcome = outcome }
end

-- The own electric pole nearest a point, within 0.75 tiles.
local function pole_at(c, p)
  local best, best_d
  for _, e in ipairs(c.surface.find_entities_filtered({ position = { x = p.x, y = p.y }, radius = 0.75,
    type = "electric-pole", force = c.force })) do
    local d = (e.position.x - p.x) ^ 2 + (e.position.y - p.y) ^ 2
    if e.valid and (not best_d or d < best_d) then best, best_d = e, d end
  end
  return best
end

local function copper(e)
  return read(function() return e.get_wire_connector(defines.wire_connector_id.pole_copper, true) end)
end

local function identity(e)
  return { name = e.name, position = { x = round1(e.position.x), y = round1(e.position.y) },
    network = read(function() return e.electric_network_id end) }
end

local function wire_count(connector)
  return read(function() return connector.real_connection_count end)
    or read(function() return #connector.real_connections end)
end

-- The shorter of the two poles' maximum wire distances at their quality.
local function max_wire(a, b)
  local function of(e)
    return read(function() return e.prototype.get_max_wire_distance(e.quality) end)
      or read(function() return e.prototype.get_max_wire_distance() end)
  end
  local da, db = of(a), of(b)
  if da and db then return math.min(da, db) end
  return da or db
end

-- Finds the pole at the phase's point and walks within reach of it; "ok"
-- once there, nil while walking, or a failed result.
local function reach(task, c, key)
  local at = task[key]
  local e = task["_" .. key]
  if not (e and e.valid) then
    e = pole_at(c, at)
    if not e then
      return failed("NO_POLE", string.format("no own electric pole at (%.1f, %.1f)", at.x, at.y), { at = at })
    end
    task["_" .. key] = e
  end
  local reached = approach.ensure(task, c, e.position, c.reach_distance)
  if type(reached) == "table" then return reached end
  if reached ~= "ok" then return nil end
  reached = approach.ensure_entity(task, c, e)
  if type(reached) == "table" then return reached end
  if reached ~= "ok" then return nil end
  return "ok"
end

local Runner = {}

function Runner.start(task)
  companion.require_companion()
  validate(task, "wire_poles")
  task.phase = "from"
end

-- Joins or parts the two reached poles' copper connectors.
local function act(task, c)
  local a, b = task._from, task._to
  if not (a and a.valid and b and b.valid) then
    return failed("NO_POLE", "a pole is gone", {})
  end
  if a == b or a.unit_number == b.unit_number then
    return failed("SAME_POLE", "from and to name the same pole", { from = identity(a) })
  end
  if a.surface.index ~= b.surface.index then
    return failed("SURFACE_MISMATCH", "the poles stand on different surfaces", {})
  end
  local ca, cb = copper(a), copper(b)
  if not (ca and cb) then return failed("WIRE_REFUSED", "a pole has no copper wire connector", {}) end
  local dx, dy = b.position.x - a.position.x, b.position.y - a.position.y
  local distance = math.floor(math.sqrt(dx * dx + dy * dy) * 100 + 0.5) / 100
  local facts = { from = identity(a), to = identity(b), distance = distance, max_wire_distance = max_wire(a, b) }
  local connected = read(function() return ca.is_connected_to(cb) end) == true
  local code
  if task.remove then
    if not connected then
      code = "NOT_WIRED"
    else
      local ok = read(function() return ca.disconnect_from(cb, defines.wire_origin.player) end)
      if ok ~= true then
        return failed("WIRE_REFUSED", "the game kept the wire between the two poles", facts)
      end
      code = "UNWIRED"
    end
  elseif connected then
    code = "ALREADY_WIRED"
  else
    if read(function() return ca.can_wire_reach(cb) end) == false then
      return failed("WIRE_TOO_LONG", string.format("the poles are %.1f tiles apart; a wire between them reaches %s",
        distance, facts.max_wire_distance and string.format("%.1f", facts.max_wire_distance) or "less"), facts)
    end
    local ok = read(function() return ca.connect_to(cb, true, defines.wire_origin.player) end)
    if ok ~= true then
      facts.from_wires, facts.to_wires = wire_count(ca), wire_count(cb)
      return failed("WIRE_REFUSED", "the game did not join the two poles", facts)
    end
    code = "WIRED"
  end
  -- Network ids as they are after the change.
  facts.from, facts.to = identity(a), identity(b)
  facts.code = code
  facts.from_wires, facts.to_wires = wire_count(ca), wire_count(cb)
  local detail = ({
    WIRED = "strung a copper wire from the %s at (%.1f, %.1f) to the %s at (%.1f, %.1f)",
    UNWIRED = "took down the copper wire from the %s at (%.1f, %.1f) to the %s at (%.1f, %.1f)",
    ALREADY_WIRED = "the %s at (%.1f, %.1f) and the %s at (%.1f, %.1f) were already wired",
    NOT_WIRED = "no copper wire joined the %s at (%.1f, %.1f) and the %s at (%.1f, %.1f)",
  })[code]
  return { status = "done", outcome = facts, detail = string.format(detail, a.name, a.position.x, a.position.y,
    b.name, b.position.x, b.position.y) }
end

-- Before any walk: both poles stand, and a new wire would reach.
local function precheck(task, c)
  for _, key in ipairs({ "from", "to" }) do
    local e = pole_at(c, task[key])
    if not e then
      return failed("NO_POLE", string.format("no own electric pole at (%.1f, %.1f)", task[key].x, task[key].y),
        { at = task[key] })
    end
    task["_" .. key] = e
  end
  local a, b = task._from, task._to
  if a.unit_number == b.unit_number then
    return failed("SAME_POLE", "from and to name the same pole", { from = identity(a) })
  end
  if task.remove then return nil end
  local ca, cb = copper(a), copper(b)
  if ca and cb and read(function() return ca.is_connected_to(cb) end) ~= true
    and read(function() return ca.can_wire_reach(cb) end) == false then
    local dx, dy = b.position.x - a.position.x, b.position.y - a.position.y
    local distance = math.floor(math.sqrt(dx * dx + dy * dy) * 100 + 0.5) / 100
    local most = max_wire(a, b)
    return failed("WIRE_TOO_LONG", string.format("the poles are %.1f tiles apart; a wire between them reaches %s",
      distance, most and string.format("%.1f", most) or "less"),
      { from = identity(a), to = identity(b), distance = distance, max_wire_distance = most })
  end
end

function Runner.tick(task)
  local c = companion.get()
  if not c then return { status = "failed", detail = "the companion character is gone" } end
  if not task._checked then
    local refused = precheck(task, c)
    if refused then return refused end
    task._checked = true
  end
  if task.phase == "from" then
    local r = reach(task, c, "from")
    if r ~= "ok" then return r end
    task.phase = "to"
  end
  local r = reach(task, c, "to")
  if r ~= "ok" then return r end
  return act(task, c)
end

local function make_task(step)
  return { from = { x = step.from.x, y = step.from.y }, to = { x = step.to.x, y = step.to.y }, remove = step.remove == true }
end

-- The plan action for tasks.register_action.
M.action = {
  runner = Runner,
  make_task = make_task,
  validate = function(step, index) validate(step, "queue_plan wire_poles step " .. index) end,
}

return M
