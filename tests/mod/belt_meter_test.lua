package.path = "mod/agentic-companion/?.lua;" .. package.path
storage = {}
game = { tick = 0 }
local force = {}
local lanes = {{},{}}
local entity = {valid=true, force=force, get_transport_line=function(i)
  return setmetatable({get_detailed_contents=function() return lanes[i] end},
    {__len=function() return #lanes[i] end})
end}
package.loaded["scripts.surfaces"] = {
  target=function() return {surface={find_entity=function() return entity end},force=force} end,
  charted=function() return true end
}
local meter = require("scripts.belt_meter")
local function row(id,name,n) return {unique_id=id,stack={name=name,count=n}} end
lanes[1]={row(1,"iron-plate",1)}
local stopped=meter.start{x=0,y=0,duration_ticks=2}
game.tick=2; meter.tick(2)
assert(next(meter.result(stopped).left)==nil)
local flow=meter.start{x=0,y=0,duration_ticks=4}
lanes[1][2]=row(2,"iron-plate",2)
lanes[2][1]=row(3,"copper-plate",1)
game.tick=4; meter.tick(4)
game.tick=6; meter.tick(6)
local result=meter.result(flow)
assert(result.status=="completed" and result.left["iron-plate"]==2 and result.right["copper-plate"]==1)
assert(result.start_tick==2 and result.end_tick==6 and result.right_per_minute["copper-plate"]==900)
lanes={{},{}}
local empty=meter.start{x=0,y=0,duration_ticks=2}
game.tick=8; meter.tick(8)
assert(next(meter.result(empty).left)==nil and next(meter.result(empty).right)==nil)
