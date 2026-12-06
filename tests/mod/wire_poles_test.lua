-- wire_poles (actions/wire.lua): the body walks within reach of the first
-- pole, then of the second, and strings a copper wire between them even
-- when they already share a network, or takes it down; a wire longer than
-- the poles reach, a missing pole or the same pole twice fails before any
-- walk; repeating it changes nothing.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path
local mock = dofile(here .. "/factorio_api_mock.lua")

local failures = 0
local function check(cond, what)
  if cond then print("ok   " .. what) else failures = failures + 1; print("FAIL " .. what) end
end

_G.storage, _G.game = {}, { tick = 1 }
_G.defines = { wire_connector_id = { pole_copper = 6 }, wire_origin = { player = 0, script = 1 } }

local own = mock.force({})
local poles = {}
local surface = mock.surface({ index = 1, name = "nauvis",
  find_entities_filtered = function(filter)
    local out = {}
    for _, e in ipairs(poles) do
      local dx, dy = e.position.x - filter.position.x, e.position.y - filter.position.y
      if e.force == filter.force and e.type == filter.type and dx * dx + dy * dy <= filter.radius ^ 2 then out[#out + 1] = e end
    end
    return out
  end })
local body = { valid = true, reach_distance = 10, force = own, surface = surface }
local walked = {}
package.loaded["scripts.companion"] = { require_companion = function() return body end, get = function() return body end }
dofile(here .. "/body_stub.lua")(package.loaded["scripts.companion"], function() return body end)
package.loaded["scripts.actions.approach"] = {
  ensure = function(_, _, position) walked[#walked + 1] = { x = position.x, y = position.y }; return "ok" end,
  ensure_entity = function() return "ok" end,
}

local units, linkmap = 0, {}
local function pole(name, x, y, reach, network)
  units = units + 1
  local links = {}
  local connector
  local e
  connector = mock.wire_connector({
    is_connected_to = function(other) for _, l in ipairs(links) do if l == other then return true end end; return false end,
    can_wire_reach = function(other)
      local o = other.owner
      local dx, dy = o.position.x - e.position.x, o.position.y - e.position.y
      return math.sqrt(dx * dx + dy * dy) <= math.min(reach, o.prototype.get_max_wire_distance())
    end,
    connect_to = function(other) links[#links + 1] = other; table.insert(linkmap[other], connector); return true end,
    disconnect_from = function(other)
      for i, l in ipairs(links) do
        if l == other then
          table.remove(links, i)
          for j, back in ipairs(linkmap[other]) do if back == connector then table.remove(linkmap[other], j) end end
          return true
        end
      end
      return false
    end,
    real_connections = links,
  })
  e = mock.entity({ valid = true, name = name, type = "electric-pole", force = own, surface = surface, unit_number = units,
    position = { x = x, y = y }, electric_network_id = network, quality = "normal",
    prototype = mock.entity_prototype({ get_max_wire_distance = function() return reach end }),
    get_wire_connector = function() return connector end })
  connector.owner = e
  linkmap[connector] = links
  poles[#poles + 1] = e
  return e, connector, links
end
local a, ca = pole("medium-electric-pole", 0.5, 0.5, 9, 1)
local b, cb = pole("medium-electric-pole", 8.5, 0.5, 9, 1)
local far = pole("small-electric-pole", 30.5, 0.5, 7.5, 1)

local wire = require("scripts.actions.wire")
local spec = wire.action
local function run(step)
  spec.validate(step, 1)
  local task = spec.make_task(step)
  task.id = 7
  spec.runner.start(task)
  local result
  for _ = 1, 5 do result = spec.runner.tick(task); if result then break end end
  return result
end

local done = run({ action = "wire_poles", from = { x = 0.5, y = 0.5 }, to = { x = 8.5, y = 0.5 } })
check(done.status == "done" and done.outcome.code == "WIRED" and ca.is_connected_to(cb)
  and done.outcome.from.position.x == 0.5 and done.outcome.to.position.x == 8.5 and done.outcome.distance == 8
  and done.outcome.max_wire_distance == 9,
  "poles on one network get a wire of their own: the outcome names both, the distance and the reach")
check(#walked == 2 and walked[1].x == 0.5 and walked[2].x == 8.5, "the body walks to the first pole, then the second")
local again = run({ action = "wire_poles", from = { x = 0.5, y = 0.5 }, to = { x = 8.5, y = 0.5 } })
check(again.status == "done" and again.outcome.code == "ALREADY_WIRED", "repeating it changes nothing")
check(cb.is_connected_to(ca) and done.outcome.from_wires == 1 and done.outcome.to_wires == 1,
  "both poles count the new wire")
local removed = run({ action = "wire_poles", from = { x = 8.5, y = 0.5 }, to = { x = 0.5, y = 0.5 }, remove = true })
check(removed.status == "done" and removed.outcome.code == "UNWIRED" and not ca.is_connected_to(cb)
  and removed.outcome.from_wires == 0, "remove takes the wire down from either end")
local none = run({ action = "wire_poles", from = { x = 0.5, y = 0.5 }, to = { x = 8.5, y = 0.5 }, remove = true })
check(none.status == "done" and none.outcome.code == "NOT_WIRED", "removing a wire that is not there changes nothing")

walked = {}
local long = run({ action = "wire_poles", from = { x = 8.5, y = 0.5 }, to = { x = 30.5, y = 0.5 } })
check(long.status == "failed" and long.outcome.code == "WIRE_TOO_LONG" and long.outcome.distance == 22
  and long.outcome.max_wire_distance == 7.5 and #walked == 0,
  "a wire longer than the poles reach fails before any walk")
local missing = run({ action = "wire_poles", from = { x = 8.5, y = 0.5 }, to = { x = 50.5, y = 0.5 } })
check(missing.status == "failed" and missing.outcome.code == "NO_POLE" and missing.outcome.at.x == 50.5,
  "a position with no own pole fails NO_POLE")
local same = run({ action = "wire_poles", from = { x = 8.5, y = 0.5 }, to = { x = 8.6, y = 0.4 } })
check(same.status == "failed" and same.outcome.code == "SAME_POLE", "the same pole twice fails SAME_POLE")
check(not pcall(spec.validate, { action = "wire_poles", from = { x = 1, y = 1 } }, 1), "a step needs from and to")
check(far ~= nil, "fixtures")

mock.assert_clean()
os.exit(failures == 0 and 0 or 1)
