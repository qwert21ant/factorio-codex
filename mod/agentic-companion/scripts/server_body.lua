-- Administrative opt-in, persisted with this save. An explicit unit number
-- adopts the previous mod's body, keeping its inventory and position.
return function(unit, previous_position, previous_surface)
  local rec = storage.companion
  if rec and rec.server_owned and rec.entity and rec.entity.valid then return rec.entity.unit_number end
  if rec and rec.player_index then error("native Codex player already bound") end
  local surface = game.surfaces.nauvis or game.surfaces[1]
  local force = game.forces.player
  local entity
  if unit then
    entity = game.get_entity_by_unit_number(unit)
    if (not entity or not entity.valid) and previous_position then
      local old_surface = game.get_surface(previous_surface)
      if old_surface then
        for _, candidate in pairs(old_surface.find_entities_filtered{position=previous_position,type="character"}) do
          if candidate.unit_number == unit then entity = candidate; break end
        end
      end
    end
    if (not entity or not entity.valid) or entity.type ~= "character" or entity.force ~= force or entity.player then
      error("migration target is not an unowned character of the player force")
    end
  else
    local pos = surface.find_non_colliding_position("character", force.get_spawn_position(surface), 32, 0.5)
    if not pos then error("no space for server character at spawn") end
    entity = surface.create_entity{name="character", position=pos, force=force, raise_built=true}
    if (not entity or not entity.valid) then error("failed to create server character") end
    if not rec and remote.interfaces.freeplay and remote.interfaces.freeplay.get_created_items then
      for name, count in pairs(remote.call("freeplay", "get_created_items")) do
        entity.insert{name=name, count=count}
      end
    end
  end
  storage.companion = {server_owned=true, entity=entity}
  return entity.unit_number
end
