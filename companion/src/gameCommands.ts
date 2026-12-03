// Stable shell paths and HTTP routes. The game handlers supply validation and help.
export const commands: Record<string, string> = {
  "game status": "connect_status", "game stop": "stop",
  "map nearby": "observe_local", "map summary": "map_summary", "map explore": "explore",
  "entity inspect": "inspect_entity", "entity place": "place_entity", "entity move": "move_entity",
  "entity rotate": "rotate_entity", "entity configure": "configure_entity", "entity recipe": "set_recipe",
  "entity requests": "set_requests", "entity copy-settings": "copy_settings",
  "factory status": "factory_status", "factory requirements": "production_requirements",
  "catalog describe": "describe_prototype", "research status": "progression_status", "research start": "start_research",
  "belt measure": "measure_belt", "belt result": "belt_measurement",
  "plan submit": "queue_plan", "plan run": "run_plan", "plan status": "plan_status", "plan cancel": "cancel_plan",
  "build check": "can_place", "build find-site": "find_placement", "build layout": "build_layout",
  "build connect": "connect_entities", "build tiles": "place_tiles", "build batch": "build_plan",
  "build ghosts": "build_ghosts", "build remove": "deconstruct_area", "build upgrade": "upgrade_area",
  "blueprint list": "blueprint_list", "blueprint show": "blueprint_describe", "blueprint export": "blueprint_export",
  "blueprint place": "blueprint_place", "blueprint capture": "blueprint_capture",
  "blueprint create": "blueprint_create", "blueprint delete": "blueprint_delete",
  "player walk": "walk_to", "player mine": "mine", "player craft": "craft_items", "player travel": "travel",
  "items fetch": "get_items", "items pickup": "pickup_items", "items insert": "insert_items", "items extract": "extract_items",
  "platform status": "platform_status", "platform create": "create_platform", "platform route": "set_platform_route",
  "rocket launch": "launch_rocket", "events log": "activity_log", "events next": "next_event",
  "watch set": "set_watch", "watch clear": "clear_watch",
};
export const groups = [...new Set(Object.keys(commands).map(path => path.split(" ")[0]))];
