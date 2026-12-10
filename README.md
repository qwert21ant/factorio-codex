# Factorio Codex

Current release: **0.44.0**.

Factorio Codex shows how Codex bots think about and architect a Factorio
factory. Two reasoning sessions plan and direct one physical character named
Codex through text-only tools; the mod does every deterministic chore, and the
strategist's thinking appears on a panel on the Codex screen.
The only active path is the project MCP server → serialized RCON bridge →
Factorio mod. Movement, reach, inventory, crafting, placement, research and
elapsed game time remain real. [Architecture](docs/ARCHITECTURE.md) explains
how the pieces fit together.

Requirements: Factorio 2.0.x with the Space Age expansion, Node.js 22.12+,
and a dedicated save. The fixed `/silent-command remote.call` bridge means
Factorio disables achievements for that save. The interface never exposes Lua,
arbitrary console commands, images, uncharted terrain, teleportation of the
Codex body or free resources. Connected spectator cameras follow Codex without
affecting its movement. Every supported save is permanently peaceful: planets
generate no Nauvis enemy bases, Vulcanus generates no demolishers, Gleba's
own bases stay (its eggs feed agricultural science), and space platforms get
no world-policy write. The body launches rockets from a silo, space platforms
are built remotely from ghosts their hub fulfils, as the game's remote view
allows, and the body itself travels to other planets as a player does: by
rocket up to a platform, aboard while it flies its route, and down by pod.
Everything on a planet keeps physical reach. The game is won when a platform
reaches the solar system edge (the `promethium-science-pack` technology,
whose spawner-capture prerequisite this peaceful save cannot meet yet, is
left for later).

The owner can explicitly run a [fresh twenty-minute benchmark campaign](docs/BENCHMARK-CAMPAIGN.md)
with one to four reasoning sessions, varied GPT-6 profiles and a fixed native
cutoff. The normal two-brain setup remains the default.

## Panel integration

The panel starts `factorio-codex serve-api` with `FACTORIO_API_TOKEN_FILE`.
It serves authenticated JSON over HTTP on loopback by default. Set
`FACTORIO_API_HOST` and `FACTORIO_API_PORT` when running in a container.
Each command sends one POST to `/api/v1/<group>/<command>` with a JSON
argument object. All requests share one game character, RCON bridge and queue.
The standalone character supports unattended ground play. Planet travel
requiring a LuaPlayer still requires a native client.

### Game CLI

Use Node 22 and build with `npm ci && npm run build`. The entry point is
`companion/dist/cli.js`. Put the base URL in `~/.config/factorio-cli/url`
(default `http://127.0.0.1:8081/api/v1`) and bearer token in
`~/.config/factorio-cli/token`. Environment overrides are `FACTORIO_API_URL`
and `FACTORIO_API_TOKEN_FILE`.

```sh
factorio-codex --help
factorio-codex research --help
factorio-codex game status
factorio-codex factory status --sections power,research --surface nauvis
factorio-codex map summary --include stockpiles --items iron-plate,coal
factorio-codex belt measure --x -29.5 --y -107.5 --duration-ticks 3600
factorio-codex belt result 1
factorio-codex belt graph --position '{"x":-29.5,"y":-107.5}' --direction both
factorio-codex power graph --area '{"left_top":{"x":-40,"y":-120},"right_bottom":{"x":0,"y":-90}}'
factorio-codex power removal --positions '[{"x":-20.5,"y":-100.5},{"x":-14.5,"y":-100.5}]'
factorio-codex map render --area '{"left_top":{"x":-40,"y":-120},"right_bottom":{"x":0,"y":-90}}' --text
factorio-codex map render --area '{"left_top":{"x":-40,"y":-120},"right_bottom":{"x":0,"y":-90}}' --layers entities,terrain,resources --text
factorio-codex catalog describe --names steam-engine,boiler
factorio-codex power history --window-ticks 3600
factorio-codex power history --since-tick 216000
factorio-codex power wire --from '{"x":-20.5,"y":-100.5}' --to '{"x":-11.5,"y":-100.5}'
factorio-codex plan submit --schema --step build_layout
factorio-codex plan submit plan.json
factorio-codex plan wait 42
factorio-codex rail route --start '{"x":2,"y":-19}' --direction 4 --segments '[{"to":{"x":50,"y":-19}},{"turn":"right","degrees":90},{"straight":3}]'
factorio-codex build check --placements '[{"name":"curved-rail-a","x":10,"y":-40,"direction":0},{"name":"locomotive","x":20,"y":-19,"direction":12}]'
factorio-codex train list --full
factorio-codex train history --station Load --limit 20
factorio-codex train schedule --train 8 --records '[{"station":"Load","wait":[{"type":"full"},{"type":"inactivity","ticks":300,"compare_type":"or"}]},{"station":"Unload","wait":[{"type":"empty"}]}]' --mode automatic
factorio-codex train couple --x 27 --y -19 --connect false
factorio-codex entity configure --x 45 --y -17 --station '{"name":"Unload","trains_limit":1,"priority":60}'
```

Group and command help, including argument schemas, works offline. Scalar
options use kebab-case. String lists accept comma-separated values or a
repeated option, and nested input accepts JSON. `catalog describe` takes
names as plain words (`catalog describe boiler offshore-pump`), and
`catalog search` joins its words into one query. Any command accepts
`--input FILE`, `--input -` (stdin) or `--input '{...}'`. Successful calls print JSON on stdout. Errors are
compact by default; `--full` includes the server's diagnostic. Waiting on
a plan from a fresh process uses the same ID. `plan wait` prints the same
answer as `plan status`, outcomes included, wherever stdout goes. A failed,
partial or cancelled plan exits with 2 from `plan wait`; request and
argument errors exit with 1. Option help gives array and number limits
(`--names <string[]> (at most 10)`).

Directions are `defines.direction` numbers: 16 ways, 0 north, 4 east, 8
south, 12 west, odd and even values between them for rails and signals.
The CLI also takes the compass names `N`, `NNE`, `NE`, `ENE`, `E`, ... `NNW`
(any case) for `--direction`, `--directions` and every `direction` and
`directions` inside JSON input or a plan file, and prints `direction_name`
beside every numeric `direction` in its JSON answers. The tools and the mod
keep the numbers.

`plan submit` answers with `needs`, `hand_craft` and, when a step is likely
to fall short before it runs, `warnings`: `TAKE_ONLY_SHORT` marks a
`get_items` with `craft: false` asking for more than the body carries and
chests and machine outputs hold; the rest could only come off a belt, which
a body standing on it often cannot pick up (`SUPPLY_SHORTFALL`).

These reads answer layout questions in one call, from charted land only,
and change nothing:

- `belt graph` folds the belts around a position into a graph: straight
  segments (from, to, length), turns, underground pairs, splitters with their
  priorities and filter, and loaders, each with its lane contents. Edges carry
  the lane mapping (straight, or a side-load onto one lane) and the splitter
  side. `--direction up|down|both`: `both` walks every belt joined to the
  start, so two feeds merging in a splitter or branches leaving it show.
  Sources (inserters, drills, output loaders), consumers (inserters taking
  from the belt, input loaders), dead ends, unwalked neighbours, chart exits
  and `truncated` (`--max-belts`, default 400, up to 1000) come with it.
- `power graph` lists the poles in an area or at positions with every copper
  wire: the pole at its other end with its name and position, by index when
  it is listed, else marked outside with its network (the pole is then a
  boundary one); one row per network (generators, accumulators and consumers
  from the mod's registry); with an area, also the consumers on no network. `power removal` is a dry run of
  removing poles (positions, or an area with `--name`): which pieces of the
  grid keep a generator, which poles are cut off, and which consumers lose
  power (`uncovered`: only removed poles covered them; `isolated`: only
  cut-off poles do).
- `map render` draws an area of at most 64 x 64 tiles anywhere charted as
  text, two characters a tile, with labelled axes, a legend of the glyphs
  used and the machines by number. `--layers` picks what it reads (default
  `entities`): `terrain` adds liquid tiles `~`, cliffs `%`, trees `t` and
  rocks `r`; `resources` adds every resource tile, also under buildings, as
  a letter and an amount level 1-4 (bounds in the legend). A cell shows a
  building first, then a cliff, a resource, a rock, a tree, a liquid tile.
  The JSON keeps what a glyph hides: each resource's tiles, total and exact
  amounts in row runs, the tiles under buildings (`covered`), liquid tiles
  in runs and cliff positions. `--text` prints the grid, legend, resource
  totals and terrain counts instead of JSON.
- `map summary --include stockpiles` lists every item held in charted own
  chests, crafting-machine outputs and belts, and in the body's main
  inventory while it stands on that surface, each with its `total` and its
  largest `holders`. A holder has `entity` (its prototype name), `kind`
  (`chest`, `machine_output`, `belt` for a connected belt run located at its
  fullest belt, `character` for the body), `position` and `count`.
  `--items` (1 to 32 item names, every quality) keeps only those items, a
  row each (`total` 0 when nothing holds one); belt runs then join only
  through belts carrying them. With `stockpiles` as the only section and no
  factory option (`--flow-items`, `--flow-fluids`, `--activity-since-tick`,
  `--surface all`, `--detail full`), it reads stock alone: the engine
  returns only stock holders, only their contents are read and the factory
  graph is skipped, so it ends in a fraction of the ticks; the result then
  has no `factory` and says `skipped: ["factory"]`.
- `power history` gives each network's minimum and average satisfaction,
  production and demand over the last `--window-ticks` (default ten
  minutes, at most six hours) or `--since-tick` (from that tick to now,
  e.g. a job's start), from samples the mod takes once a second of the 16
  busiest networks; no polling is needed. The mod keeps ten minutes of
  one-second samples and six hours of minute rows rolled up from them:
  `resolution` says which a network's answer used (`second`, `mixed` or
  `minute`), `samples` counts one-second samples either way, and a minute
  row counts whole, so `first_tick` may be up to a minute before the
  window. `covered_from_tick` and `beyond_history` say when the request
  reaches back further than the kept history. A merged or split network
  gets a new id with its own history; the old id stays readable.
- `catalog describe` gives an entity's `directions` (`[0, 4]` for a steam
  engine, `[0]` for a chest), `slots` by role, its item's `stack_size` and
  its `fluid_ports` facing north; an underground belt its
  `max_underground_distance` (5: four tiles between entrance and exit), an
  inserter its `max_items_per_second` and `hand_size` with the research
  bonus now. It takes at most 10 names a call. `build check` and a `build layout`
  dry run check the direction the game will build: asking a steam engine
  for 12 gives 4, with a `direction_warning` (`direction_warnings` in a
  layout) naming the requested and the actual direction.
- `build layout --check-only true` checks a layout without building. Its
  answer: `ok`; `anchor` (the given one or the site found); `rotation` (0,
  the layout as given); `failed` (`{index | connection, code, reason}`,
  indexes 0-based into `entities` and `connections`); `placed` (each
  placement and route piece in build order, left out when a placement or
  route fails); `materials`, the bill (`count`, `carried`, `in_stock`,
  `short`, `hand_craftable`, ...), which covers the whole layout also when
  something fails: the failed placements' items and starter items and the
  routes that were found; `replaces` (`{index, name, x, y, direction,
  existing: {name, x, y, direction}, change}`): a placement over an own
  entity the build turns (`rotate`: the same entity facing another way) or,
  in `mode ghosts`, replaces (`replace`: another of its fast-replace group
  in its footprint); a hand build fails `BLOCKED` over any other entity; `clears` (how many placements' footprints hold trees or
  rocks the build mines); `ground_items` (`{index, note}`: stacks lying on a
  footprint, picked up first); `direction_warnings` (`{index, name,
  requested, will_face, directions, note}`); `unobtainable` (the
  `ITEM_UNOBTAINABLE` rows, also in `failed`, checked once every placement
  fits); `recipe_locked` (recipes not researched yet; not a failure);
  `rails` (each rail route: `route`, `start`, `direction`, `first_index`,
  `pieces`, `rails`, `end`);
  `supply_route_estimate`; and, once everything fits, the survey:
  `inserters`, `belt_ends`, `unpowered`, `isolated_poles`, `on_ore`,
  `mixed_ore`, `drill_ore`, `open_fluid_ports`, `belt_joins`, `port_fluids`.
  `mode ghosts` adds `already` and `needs_planned_tiles` (entity indexes),
  `tiles` and `missing` (what a platform hub lacks); its `materials` rows
  are `{item, count, in_hub}`. Only fields with something to say are
  present.

`power wire --from --to` strings a copper wire between two standing poles,
also on one network (`build connect --kind power` only routes new poles);
`--remove true` takes it down. It is a one-step plan (also the plan step
`wire_poles`): the body walks within reach of each pole; wires cost no item.

Rails and trains (Factorio 2.0 rails; every rule below was measured in a
native 2.0.77 game):

- Every rail piece is placed by the item `rail`: `straight-rail` takes 1,
  `half-diagonal-rail` 2, `curved-rail-a` and `curved-rail-b` 3 (elevated
  pieces the same; `rail-ramp` and `rail-support` are their own items).
  `build check`, `entity place`, `build batch` and `build layout` take a
  piece by its entity name. Rails face 8 ways (0, 2, ..., 14); a straight or
  half-diagonal piece reads `direction % 8` back. The game snaps a piece's
  centre to a parity of the 2 x 2 rail grid that depends on the piece and its
  direction (`catalog describe` lists it under `rail.centre`); a train stop
  snaps to odd x and y. `build check` checks where the game will build it,
  says when that moved it (`position_warning`), and gives the piece's
  `rail_ends` (where each end is and the direction a train leaves through
  it) and the `tiles` its track crosses.
- `rail route` lays a route out without building: from `--start` heading
  `--direction` (0 north, 4 east, 8 south, 12 west), `--segments` of
  `{"straight": n}`, `{"to": {x, y}}` on the line ahead, or
  `{"turn": "left"|"right", "degrees": 90}` (multiples of 22.5). It returns
  each piece with its position, direction and rail count, the route's
  `end` (to chain the next route from), the bill and the area. A 90-degree
  turn is four curves (12 rails) and moves the track 13 tiles along and 13
  across; 45 degrees is two curves (6 rails), 9 along and 4 across; a U-turn
  puts the return track 26 tiles across. `build layout` takes the same
  routes as `rails` (`start` is an offset from the anchor, up to 8 routes
  and 400 pieces) and builds them with the layout's stops, signals and
  other entities; stops, signals and rolling stock in a layout with rails
  are placed after the rails and checked by the game then (`AFTER_RAILS`).
- A locomotive or wagon needs a rail under it: `build check` says `NO_RAIL`
  otherwise, and on a rail gives `on_rail`, `will_face` (the nearer of the
  rail's two headings to `direction`, ties clockwise) and `couples_with`.
  Cars placed 7 tiles apart on one track couple by themselves; `entity
  place` returns the train and its cars in order with the way each faces.
  Fuel goes in with `items insert` (the game routes it to the fuel slots).
  `train couple --x --y [--connect false] [--side front|back|both]` joins or
  splits a train at a car (the body walks there). `build remove` of a car
  gives back the car with its cargo and fuel, or fails `INVENTORY_FULL`.
- A stop serves trains moving the way it faces and stands on their right,
  two tiles from the rail's centre line; the leading locomotive stops with
  its centre 3 tiles short of the stop. A signal governs trains moving
  opposite to the way it faces, on their right; a lone signal makes its
  track one-way (no path the other way). `build check` gives a stop's
  `serves` and a signal's `governs` with the `rail` beside it, and says where
  the track must run when there is none. `entity configure --station`
  sets a stop's `name`, `trains_limit` (null: none) and `priority` (0-255);
  `entity inspect` shows them with the trains heading there, the stopped
  train, a signal's state and a rail's block.
- `train schedule` sets a train's records (station and wait conditions:
  `full`, `empty`, `item_count`, `inactivity`, `time`, `fuel_item_count_any`,
  ..., joined with `compare_type` `and`/`or`), interrupts (`name`,
  `conditions`, `targets`), `group`, `--mode automatic|manual` and
  `--go-to n`. It runs in the plan queue in its turn without walking (a
  train's window opens from the map) and reads the schedule back
  (`SCHEDULE_REJECTED` restores the old one).
- `train list` gives each train's cars in order (cargo, fuel, `no_fuel`),
  state (`on_the_path`, `no_path`, `wait_station`, `destination_full`, ...),
  mode, speed, record and schedule, the station it stands at, its path
  (destination stop and length) and the signal it waits at. `train
  history` reads the mod's ring of the last 200 arrivals, departures and
  stops (`no_path`, `destination_full`, `no_fuel`, `manual`) with cargo, and
  per train and station the arrivals, average lap and average stay. A train
  that stops for no path, a full destination or no fuel wakes `events next`
  as `train_stopped`.
- `blueprint capture` keeps station names and limits; `blueprint place` of
  a blueprint with rails or stops rounds its position to even tiles so the
  pieces stay on the rail grid. Rolling stock is not captured.

`plan wait` and `plan status` give a plan's `queued_tick`, `started_tick`
and `finished_tick`. The last 100 ended plans stay readable: once a plan's
full record is pruned it answers with `summary_only: true`, its status,
ticks, steps and failing step.

## Quickstart

You need Factorio 2.0 with Space Age, Node.js 22.12 or newer, and the
[Codex CLI](https://github.com/openai/codex). The server commands run on
Linux; the game client that plays the Codex body can run on the same machine
or another one on your network.

### 1. Install and build

```sh
git clone <this repository> factorio-codex && cd factorio-codex
npm ci
npm run build          # companion/dist/cli.js, the factorio-codex CLI
npm run package:mod    # dist/agentic-companion_<version>.zip, for a client on another machine
```

`node companion/dist/cli.js` is the `factorio-codex` CLI; later sections
write it as `factorio-codex`.

### 2. Configure

Start Factorio once so it creates its user-data folder, then:

```sh
node companion/dist/cli.js setup     # loopback RCON settings, installs and enables the mod
node companion/dist/cli.js doctor    # checks config, RCON, mod and protocol
```

`setup` writes `~/.config/factorio-codex/config.json` (mode 0600) with a
generated RCON password, installs the `agentic-companion` mod into your
Factorio `mods/` folder, and enables loopback RCON in Factorio's `config.ini`.
`doctor` reports RCON as unreachable until a server is running.

### 3. Create and start a server

Each run lives in its own directory. `server create` makes a fresh peaceful
Space Age save there with a run-local mod set; `server start` launches the
headless server (game port 34197, RCON on 127.0.0.1:19015) and returns once the
mod protocol and version check pass.

```sh
RUN_DIR="$HOME/factorio-codex-runs/first-run"
node companion/dist/cli.js server create "$RUN_DIR" [--seed <n>] [--factorio <path>]
node companion/dist/cli.js server start "$RUN_DIR" [--bind <address>] [--factorio <path>]
```

The Factorio executable is found through `FACTORIO_BIN`, the standard Steam
locations, or `--factorio <path>` (the full game or the headless build, with
Space Age data). `server start` also records `$RUN_DIR` as the current run: the
MCP bridge reads the ledger at `$RUN_DIR/operations.json` while that server is
running. `server stop "$RUN_DIR"` saves over RCON and shuts it down; starting
the same directory again resumes the save.

### 4. Join as the Codex player

The mod binds the connected player named exactly `Codex` and uses that
player's own character as the body; it never creates one. Any other player who
joins becomes a characterless spectator that follows Codex. The server does
not verify user names, so join with a client whose multiplayer name is `Codex`:

- Use the standalone (non-Steam) Factorio build. The Steam build replaces the
  name with your account's.
- Give that client its own write-data folder with a `player-data.json` of
  `{"service-username":"Codex"}`, and a `mods/` folder with the
  `agentic-companion` mod of the same version as the server (the folder `setup`
  installed, or the zip from `npm run package:mod`) enabled beside `base`,
  `elevated-rails`, `quality` and `space-age`.

On Linux, with a standalone install at `<factorio>`:

```sh
CLIENT="$HOME/factorio-codex-client"
mkdir -p "$CLIENT/config" "$CLIENT/mods"
printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s\n' "$CLIENT" > "$CLIENT/config/config.ini"
echo '{"service-username":"Codex"}' > "$CLIENT/player-data.json"
cp dist/agentic-companion_*.zip "$CLIENT/mods/"
echo '{"mods":[{"name":"base","enabled":true},{"name":"elevated-rails","enabled":true},{"name":"quality","enabled":true},{"name":"space-age","enabled":true},{"name":"agentic-companion","enabled":true}]}' > "$CLIENT/mods/mod-list.json"
<factorio>/bin/x64/factorio --config "$CLIENT/config/config.ini" --mod-directory "$CLIENT/mods" --mp-connect <server-host>:34197
```

On Windows, `scripts/launch-native-client.ps1 -Address <server-host>:34197
[-FactorioBinary <path to factorio.exe>]` prepares the same isolated client
(it takes the mod from the Windows checkout's `dist\` folder: build the zip
with `npm run package:mod` on the server, which needs bash and `zip`, and copy
it there) and starts it at 4K with maximum graphics
quality. The server log shows `[JOIN] Codex joined`; the server pauses while
nobody is connected, so the game clock runs only while the Codex client is in.

You can take the body over with mouse and keyboard at any time: real control
input parks the bot's queue, which resumes about five seconds after your last
input.

### 5. Start the supervisor in the repository

For supervised runs, start the supervisor with an explicit MCP role:

```sh
codex -c 'mcp_servers.factorio={command="./scripts/start-factorio-mcp",args=["--role","supervisor"],enabled=true,required=true,startup_timeout_sec=180,tool_timeout_sec=600}'
```

Trust the project when Codex asks. This override starts the full-surface
`factorio` MCP server with `--role supervisor` before it connects, so both
ordinary `stop` and `stop` with `keep_upkeep: true` carry `stop/supervisor`.
`scripts/start-factorio-mcp` installs locked dependencies on first use. Ask
for `connect_status`; it should report `connected` with the Codex body.

The shared `.codex/config.toml` deliberately leaves the role unspecified for
solo play and general connections. Plain `codex` uses that configuration and
reports `unknown`; it is not the supervisor launch. To change an existing
session's role, restart it with the command above before issuing supervisor
calls. The pilot and planner use their own explicit launches in section 7.

### 6. Play with one bot

One Codex session with the full surface can play alone. Start it with the
same isolation overrides as the role sessions below, which remove the
built-in web search, multi-agent tools and memories:

```sh
codex -c 'web_search="disabled"' -c agents.enabled=false -c features.memories=false \
  -c features.multi_agent_v2=false
```

Paste the solo prompt
from [prompts/pilot.md](prompts/pilot.md#solo-one-session): the session reads
the `factorio-player` skill, chooses its own priorities and research, and
queues its own plans. Without a ledger there is no run recorder and no thought
panel in the game; for those, use the two-session setup below.

### 7. Two sessions: planner and pilot

The normal setup runs two sessions around the one body:

- **The planner** (the strategist role) uses only the read-only MCP surface and
  is the sole writer of the run's ledger, `$RUN_DIR/operations.json`, through
  the `ledger-apply` CLI. It sets NOW/NEXT/LATER priorities, picks research,
  and publishes build packages that it designed and dry-ran.
- **The pilot** uses the full surface and is the only gameplay writer. Its MCP
  process, started with `--role pilot`, also runs the package bridge: about once
  a second it reads the ledger and queues each new package into the body's
  FIFO, in ledger order, after the mod's placement check, and queues the
  ledger's research list. Packages wait as `waiting_surface` while the body is
  on another surface; outcomes go to `$RUN_DIR/package-queue.json`, and a
  failure reaches both roles as `package_failed`.

Prepare the run directory, with a unique run `id` for every run:

```sh
mkdir -p "$RUN_DIR/notebook/strategist" "$RUN_DIR/notebook/pilot"
cat > "$RUN_DIR/run-identity.json" <<EOF
{
  "id": "first-run",
  "release_sha": "$(git rev-parse HEAD)",
  "baseline_save_sha256": "$(sha256sum "$RUN_DIR/save.zip" | cut -d' ' -f1)",
  "save_identity": "fresh peaceful Space Age save",
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "roles": [
    {"id": "pilot", "role": "pilot", "model": "gpt-6-luna", "reasoning": "low", "fast": true, "ledger_writer": false},
    {"id": "strategist", "role": "strategist", "model": "gpt-6.1-sol", "reasoning": "medium", "fast": false, "ledger_writer": true}
  ]
}
EOF
```

The `run` object becomes part of the ledger: `baseline_save_sha256` is the
hash of the starting save (take it before a `server stop` rewrites it), and
`roles` records the profiles (`model` is one of `gpt-6-luna`, `gpt-6.1-sol`,
`gpt-6-sol`, `gpt-6-astra`).
Then start the two sessions from the repository root in two terminals. Each
override names a complete MCP server table, `--add-dir` lets each session
write its notebook folder (and the planner its ledger) outside the repository,
and the isolation overrides remove the built-in web search, multi-agent tools
and memories. Shell stays on for `ledger-apply`, so not reading earlier runs
stays an instruction rule:

```sh
# pilot: full surface, package bridge on
codex -m gpt-6-luna -c 'model_reasoning_effort="low"' \
  -c 'model_reasoning_summary="detailed"' --add-dir "$RUN_DIR" \
  -c 'model_provider="factorio-openai"' \
  -c 'model_providers.factorio-openai={name="OpenAI",wire_api="responses",requires_openai_auth=true,stream_idle_timeout_ms=180000,stream_max_retries=0}' \
  -c 'web_search="disabled"' -c agents.enabled=false -c features.memories=false \
  -c features.multi_agent_v2=false \
  -c 'mcp_servers.factorio={command="./scripts/start-factorio-mcp",args=["--role","pilot"],enabled=true,required=true,startup_timeout_sec=180,tool_timeout_sec=600}'

# planner: read-only surface only
codex -m gpt-6.1-sol -c 'model_reasoning_effort="medium"' \
  -c 'service_tier="default"' \
  -c 'model_reasoning_summary="detailed"' --add-dir "$RUN_DIR" \
  -c 'model_provider="factorio-openai"' \
  -c 'model_providers.factorio-openai={name="OpenAI",wire_api="responses",requires_openai_auth=true,stream_idle_timeout_ms=180000,stream_max_retries=0}' \
  -c 'web_search="disabled"' -c agents.enabled=false -c features.memories=false \
  -c features.multi_agent_v2=false \
  -c 'mcp_servers.factorio={command="./scripts/start-factorio-mcp",args=[],enabled=false}' \
  -c 'mcp_servers.factorio-readonly={command="./scripts/start-factorio-mcp",args=["--surface","read-only","--role","strategist"],enabled=true,required=false,startup_timeout_sec=180,tool_timeout_sec=600}'
```

Both launches use the native OpenAI provider with the existing ChatGPT account,
a three-minute stream-idle timeout and no automatic stream retries. This is
independent of MCP startup and tool timeouts. Verify the effective configuration
and reconcile accepted plans after a stream failure as described in
[role launch validation](docs/LIVE-VALIDATION.md#launch-the-role-sessions).

The read-only surface registers only the 25 read-only tools; the four that
build (`build_layout`, `connect_entities`, `blueprint_place`, `place_tiles`)
are dry runs there. Fast mode for the pilot is optional; set the pilot's
`fast` in `run-identity.json` to what you actually run.

1. Paste each session's preparation prompt from
   [prompts/planner.md](prompts/planner.md) and
   [prompts/pilot.md](prompts/pilot.md), with `<run-dir>` and `<run-id>`
   filled in. The planner initializes the ledger at revision 1 with no
   packages; neither session acts in the game.
2. Optionally start the [run recorder](#run-recorder) in a third terminal; it
   prints `GO` when its baseline is taken. `--variant` and `--change` are
   required labels. The thought panel needs `--pilot-rollout` and
   `--strategist-rollout`: each session's rollout file under
   `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` (the newest one when you
   start that session).
3. Paste each session's `GO` message. From then on the planner writes packages
   and research into the ledger, and the pilot's bridge queues them; the pilot
   handles failures, an empty queue and anything needing local judgment.

Stop by interrupting both sessions, then `server stop "$RUN_DIR"`. Before you
resume a stopped run, call the `stop` tool once with `keep_upkeep: true` from a
full-surface session so no old package moves the body. Packages written
before that stop stay held until the planner writes a new ledger revision, so
ask it for one when you resume. The full supervised procedure is in
[live validation](docs/LIVE-VALIDATION.md).

## Install and use

Each run directory owns its fresh peaceful Space Age save, logs, PID, a
run-local mod directory (base, elevated-rails, quality, space-age, and the
companion), the ledger `operations.json`, the package queue record
`package-queue.json`, and the role notebook. `server start` verifies the mod
protocol and version before returning; `server stop` saves over RCON before
shutting down.

The CLI supports `setup`, `doctor [--json]`, `mcp [--surface full|read-only]`,
`ledger-apply`, `server`, and `runs` (record, continue, interrupt, mark-assisted, compare).

## Roles

Live play uses exactly two persistent reasoning sessions around one physical
body and one FIFO plan queue.

- **The strategist** (`gpt-6.1-sol`, `medium` reasoning, normal speed) is the strategist
  and architect. It owns coordinate-free NOW/NEXT/LATER priorities and designs
  build packages of its own layouts or this run's blueprints, dry-run with
  `check_only`. It uses only the read-only MCP surface and is the sole writer of
  `operations.json`, through `ledger-apply`.
- **The pilot** (`gpt-6-luna`, `low` reasoning, fast mode) is the foreman and the
  sole gameplay writer. It waits on `next_event` and handles failed packages,
  an empty queue, and anything needing local judgment with goal-level actions.
  It sends no reports.

The strategist's packages queue themselves: the pilot's full-surface bridge watches the
ledger and queues each new package into the FIFO in ledger order, honouring
`after_package_id`, as a plan with source `package:<id>` after the mod's own
placement check, and only while the body is on the package's `surface`
(otherwise it shows `waiting_surface`; a package never holds `travel`).
Outcomes are recorded in `package-queue.json`; a rejected or
failed package surfaces as `package_failed` in `next_event` and in
`activity_log`. A package may declare up to three `verify` metrics (an item
made per minute, or the state of the line at a position); the bridge measures
them once, two minutes of game time after the package's plan ends, and reports
`package_verified` or `package_unmet` with the measured values, fixing and
re-queuing nothing; a failed or cancelled plan's metrics are `not_measured`. The strategist selects research the same way: the ledger's
`research` list (technologies in queue order) is queued by that bridge once
per revision, skipping what is already researched or queued, and recorded in
`activity_log`. To edit the whole queue instead, the ledger accepts
`research: {mode: "replace", technologies: [...]}` with up to seven distinct
technologies; explicit `technologies: []` clears it. Omitted research and ordinary
empty lists remain no-ops. The full replacement is validated before mutation;
prerequisites must be researched or earlier in that replacement. Native progress
is retained through suspension and reselection. The existing full-surface
`start_research` tool exposes the same `mode: "replace"` with `technologies`,
while single-technology and list inputs default to append. Replies include
`research_queue` and `current_research` (`false` when idle). Replacement activity
records its intent and `replaced` or `failed` outcome. The bridge records an
uncertain response as `unknown`, then recovers the save-local origin receipt
without replaying an applied replacement after research advances. Its successful
record keeps the actual application tick for save-rollback handling. Every tool result carries `orders` (revision, NOW, package
statuses) once each time the ledger revision changes. The ledger is the strategist's
only channel to the pilot.

Each run has a markdown notebook at `<run_dir>/notebook/` with one folder per
role (`notebook/strategist/`, `notebook/pilot/`). Each role writes its own folder and
reads either at any time, including exact positions and maps observed in that
run, and keeps a short `INDEX.md`; nothing is imported or carried to another
run. A package may name up to three notes.

Neither role calls `list_threads`, `read_thread`, or `wait_threads`, and after a
context compaction each re-reads its goal file and `SKILL.md` first. Gameplay
rules live in the repo-local `factorio-player` skill: `SKILL.md`, a short
Factorio intro with mechanics, rates and generic principles (`PLAYER-KNOWLEDGE-v1.md`), a reference for
rates and layout geometry (`FACTORIO-REFERENCE.md`), and one goal file per role.

**Human takeover.** Real control input on the native `Codex` client (movement,
mining, building, opening a GUI, holding an item) parks the FIFO; nothing is
cancelled and `queue_plan` still queues. Every `fifo` block,
`factory_status.body` and `observe_local.character` report `human_control`.
The mod resumes about 5 s after the last input. Hovering, map view and camera
movement never park it. `next_event` reports `human_hold_started` and
`human_hold_ended`.

**Thought feed.** Spawn both roles with `-c model_reasoning_summary=detailed`.
The run recorder tails both role rollout files (`--pilot-rollout`,
`--strategist-rollout`) and forwards each reasoning summary and assistant
message, never tool calls or outputs, to `thoughts.jsonl`, and the ledger
writer's (the strategist; the pilot in a solo trial) through the mod's `say` RPC
at most one line per second, split into lines of at most 600 characters. The mod
shows them in the role's colour, never in game chat, and keeps the
last 8 lines in an always-visible left-side panel under the strategist's NOW line,
which the recorder sends through `say_now` whenever the ledger's NOW objective
changes. The text is also saved to the recorder's
`~/.local/share/factorio-codex/runs/run-<id>/thoughts.jsonl`, each line with
`ts` (the source rollout timestamp) and `said_at` (the timestamp when a successful
`say` acknowledgement arrived, or null if no successful acknowledgement was
recorded). A lost reply can leave game acceptance unknown. When a rollout
pointer changes, complete thoughts already in the replacement file and pending
thoughts from the retired session are saved with `said_at: null`; preparation
history never enters the live display backlog. Newly appended thoughts then
use the next available feed tick, subject to live ordering and the one-line
limit. Hidden roles, displaced overflow beyond the 200-chunk live queue, failed
`say` calls, and pending chunks at orderly shutdown are also saved with null.
Shutdown waits for in-flight acknowledgements before closing the connection.
Supervisor dispatch time is separate: dispatch-to-rollout delay occurs before
this feed receives a thought and must not be attributed to its queue. The feed is
output only: game chat never controls the bot, and the panel never triggers a
takeover hold.

**Stop.** `stop` takes `{}` and cancels the active plan, queued plans and
character crafting; committed physical effects remain. Upkeep then stays off
until a plan finishes, unless the call passes `keep_upkeep: true` (the
retained-work reconciliation does). Neither role calls it.
Under `AGENTS.md` the supervisor alone uses it for an explicit stop by the human player,
retained-work reconciliation, or recorded emergency quiescence during
replacement.

## What the mod does by itself

- **Line tracking.** The mod groups machines into production lines (same
  product, near each other) on build, removal and recipe events, and samples
  each machine every 30 ticks through stored references. Each line has a
  `state` (`running`, `starved` with the missing item or fluid as `cause`,
  `output_full` (`outlet_no_fuel` when a dry burner inserter takes from it),
  `depleted` with the ore a drill ran out of, `no_fuel`, `no_power`,
  `no_heat`, `disabled`, `idle` with `no_recipe` or `recipe_not_researched`),
  the position that causes a problem, on a running line `degraded` (its
  worst member problem and where), `rate_per_min`, `max_per_min` (what its
  machines make a minute at full duty: crafting speed with modules, beacons
  and quality x (1 + productivity) / recipe energy x product amount, or a
  drill's mining speed with its bonuses), `utilisation` (`rate_per_min` /
  `max_per_min`), `share_10m` (the share of about the last ten minutes in
  each state, once the line was not running nearly all of it), `fuel_s`
  (seconds of fuel left at the measured burn rate by its lowest burner member
  of those burning, 0 when one is out), on a `no_power` line `network_id`
  and, when that network has generating lines, `supply_states` (at most three,
  stalled first: line, state, degraded, position, `fuel_s`; shown once per
  network and on line rows for one network only), `hand_fed` (a character
  transfer in the last minute), `self_sustaining` (a minute of running with
  no character transfer, no stall and no member out of fuel or power) and, from the second hand transfer into or out of
  its machines within ten minutes, `hand_transfers`: such a line is served by
  hand, not automated, and costs body time. There are no proofs or validation windows.
- **Auto-supply.** `get_items`, `place_entity`, `insert_items`, `build_plan`,
  `build_layout` and `blueprint_place` fetch what they lack: from the nearest own
  chest or machine output, then loose items at an own drill's drop position
  (belts only when nothing else holds it), else by smelting ore in an own
  furnace or hand-crafting with intermediates up to four levels deep (queued
  crafts count, so nothing is crafted twice), else by hand-gathering a raw
  resource from a tile no own building covers, also ore own drills mine when
  none of their output can be taken now. A shortfall is reported
  as `SUPPLY_SHORTFALL` with each missing item and why; what exists is
  carried, and own lines that make a missing item add their `rate_per_min`
  and `expected_minutes` for the rest. `build_layout` fetches its whole bill
  in one supply before the first placement (what the inventory has no room
  for at its step), and fails `LAYOUT_CHECK_FAILED` with nothing placed when an item cannot be had.
- **Auto-clear.** Placement mines trees and rocks in the footprint first.
- **Power model.** Each `factory_status` power row splits production by
  source (steam, solar, burner, nuclear), adds accumulator charge,
  `sustained_w` (solar at the planet's day-average light) and `headroom_w`,
  and, when demand exceeds `sustained_w`, `add_to_cover` with both ways to
  cover it, `steam` (engines, boilers, pumps) and `solar` (panels,
  accumulators); the bot chooses. Counts come from the
  entity registry, never a read-time scan.
- **Settings at build time.** Inserter filters and stack size, splitter
  priorities and filter, and chest slot limits or storage filters given as
  `settings` on `build_layout`, `build_plan` and `blueprint_create` entities
  are applied as each entity is built (blueprint ghosts carry them);
  `move_entity` and `copy_settings` carry them, and `configure_entity`
  changes them later.
- **Recoveries.** Stepping off a belt, leaving a placement footprint, mining an
  owned blocker that encloses the body, one re-approach after an out-of-reach
  result, and one retry of a partial insert happen inside the action.
- **Upkeep.** While no queued plan would take the body, no hold is active, and some plan has
  finished since the last emergency stop (a stop is never undone by upkeep;
  one with `keep_upkeep` leaves it on),
  the body, within 96 tiles of it (after two minutes with the FIFO empty, also of the last four
  sites where pilot or package plans began), refuels dry or low burner machines (with any fuel of the machine's fuel
  category, such as nutrients for a biochamber) and brings the current
  research's science packs to labs that accept them and have room, from own
  stock, as a plan with source `upkeep`; any queued plan takes the body at the
  next step boundary. A lab and pack that took nothing are not tried again
  for 600 ticks; with no research active no lab is fed, and `factory_status`
  shows a `research_idle` problem. Upkeep works only on the body's planet
  surface, never aboard or in transit. Just before a queued plan starts, a
  machine within 96 tiles of the body or of those last four sites dry for a
  minute gets one upkeep plan first (at most once in two minutes), which moves
  no item that plan names and walks back. It serves what upkeep serves near
  the body, but within 96 tiles of those sites only dry burners: low-fuel
  burners and labs there wait for two minutes with the FIFO empty.
- **Several surfaces.** Lines, stock, flows and problems are kept per surface.
  `factory_status` details the body's surface (or the one named in `surface`)
  and summarises every other one with buildings in `elsewhere`, so the Nauvis
  factory stays in view from orbit or another planet. Physical plan steps
  carry their surface; when the body leaves it, unfinished plans for it end
  with `SURFACE_LEFT`. Machines that freeze on Aquilo show `frozen`.
- **Background crafting.** Hand-crafting runs while the body keeps working; a
  later step that needs the item waits for it.
- **Charting.** Every minute on a planet, and once on arrival, the force
  charts the chunks around the body, so patches and water appear without
  scouting walks; `explore` walks toward uncharted land, charting as it goes,
  until a wanted patch is in view.
- **Blueprints.** The mod keeps this run's blueprints as real blueprint items:
  capture a build that works once, then stamp it again by hand or as ghosts.
  Nothing is imported; an export is a string for the notebook.

## MCP tools

The full surface has 68 tools; the read-only surface used by the strategist has 34.
Every read-only result carries `fifo` (`active_plan_id`, `queue_depth`,
`idle_seconds`, `human_control`). Heavy reads (`map_summary`, a full
`observe_local`, route and site searches, dry runs, blueprint capture and
description) run in the game as jobs spread over ticks; the bridge polls
`get_job` and returns the same result shape.

| Tool | Surface | Purpose |
| --- | --- | --- |
| `connect_status` | both | config, RCON, mod and protocol check; binds the `Codex` player |
| `factory_status` | both | the single routine read: lines, problems, power by source with `add_to_cover` (steam and solar) and, short of power, `supply_states` (the generating lines on that network), stock, research, body (state, surface, health), patches with their `bbox` outline (mined ones with `minutes_left` and `remaining_fraction`, crude oil with `yield_percent`), one line per space platform, `elsewhere` (one line per other surface with buildings), `unlocked_locations`, `destroyed` problem rows for own buildings lost, the game's own `alerts` by type (`train_no_path` and `train_out_of_fuel` from the trains themselves when the game gives none: a server-owned body has no player alerts); `surface`, `since_tick`, `sections` (only the parts named; `logistics`, the robot networks, only when named) |
| `next_event` | both | waits up to 25 s for `plan_ended` (with the plan's outcomes and inventory change; `repeat` on a code that keeps ending the same step, `recent_draws` on `SUPPLY_SHORTFALL`), `research_finished`, `queue_empty`, `new_problem`, `watch_fired`, `entities_lost`, `package_failed`, `orders_changed`, `human_hold_started`/`ended`, `rocket_ready`, `rocket_launch_ordered`, `rocket_launched`, `cargo_delivered`, `platform_state_changed`, `platform_arrived`, `travel_phase`, `body_surface_changed`, `train_stopped` (a train with no path, a full destination or no fuel), or `timeout` |
| `activity_log` | both | recent plan outcomes with `source` (`pilot`, `upkeep`, `package:<id>`), cancels with their `origin`, blueprint changes, and package statuses (with `footprint_changed`); `changes` reads the change journal of who built, removed, rotated or changed what |
| `build_layout` | both (read-only: dry run) | build a layout of offsets from an `anchor` or a found `site`, with recipes, starting items, settings and belt/pipe/power connections; `mode: ghosts` for robots; `platform` marks ghosts and foundation tiles on a space platform for its hub to build; a dry run also reports, as data, inserters, belt ends, unpowered machines, isolated poles, `on_ore` (non-drill buildings over ore), `mixed_ore` (drills whose area holds another resource), `open_fluid_ports` (fluid connections that meet nothing) and `port_fluids` (each fluid-recipe crafter port's recipe fluid and what its system carries) |
| `connect_entities` | both (read-only: dry run) | belt, pipe or power route of up to 200 pieces between entities or free tiles, underground past obstacles |
| `blueprint_list`, `blueprint_describe`, `blueprint_export` | both | this run's stored blueprints; export is a string for notes, never imported |
| `blueprint_place` | both (read-only: dry run) | build a stored blueprint by hand or as ghosts, or as ghosts on a space platform; its dry run also reports `on_ore`, `mixed_ore`, `open_fluid_ports` and `port_fluids` |
| `place_tiles` | both (read-only: dry run) | lay landfill, stone path, concrete, foundation or ice platform over an area or up to 1,024 positions, nearest first; a dry run counts the items |
| `set_watch`, `clear_watch` | both | up to 16 watches per role on a force production rate, consumption above production, or a line's rate; one fires once as `watch_fired` in `next_event` when crossed and re-arms after 60 s at least 10% clear |
| `platform_status` | both | space platforms: state, location, trip, speed, schedule, hub slots and requests; `detail: full` for one platform adds foundation, hub contents, entities, thrusters and turrets by name (with ammo), damage, losses since the last departure and `ghosts.missing` |
| `map_summary` | both | full flow graph of the charted factory on one surface (`surface`; `"all"` sums flows); `include` adds `stockpiles`, `sites`, `patches`, `power`, `problems`, `flows_all`; stockpile holders carry `entity` (prototype name) and `kind` (`chest`, `machine_output`, `belt`, `character`: the body's main inventory); `items` limits stockpiles to named items, and with `stockpiles` alone reads stock only (no `factory`, `skipped: ["factory"]`) |
| `observe_local`, `inspect_entity` | both | nearby entities (`radius` 1-30; `character.inventory` is what the body carries) and exact entity state with settings, temperature and `frozen`, up to 64 positions, each read on the entity whose footprint holds it (an empty position is an error naming the nearest entity; own entities anywhere charted; `surface` on `inspect_entity`), or an `area` of at most 64 x 64 charted tiles listing own entities as compact rows (an underground belt with `belt_to_ground_type`); belts give `lanes` and `lane_mix`, inserters `holding`, and `trace: up\|down` walks belt lanes to their sources over own belts in charted chunks |
| `belt_graph` | both | the belt system around a belt as a graph: segments, turns, underground pairs, splitters (priorities, filter), loaders with lane contents; edges with lane mapping and splitter sides; sources, consumers, ends, unwalked neighbours, chart exits; `direction: up\|down\|both`, up to 1,000 belts |
| `power_graph`, `power_removal` | both | poles in an area or at positions with every copper wire (the far pole's name and position, inside or outside), boundary poles, networks (generators, accumulators, consumers); `power_removal` is a dry run listing cut-off poles and consumers that would lose power |
| `rail_route` | both | the rail pieces a route takes from a start point and heading through straight runs, points ahead and 22.5-degree-multiple turns: positions on the rail grid, directions, rails per piece, the end to chain from, the bill; arithmetic only |
| `train_status`, `train_history` | both | the force's trains: cars in order with cargo and fuel, state, mode, speed, schedule, station, path, signal, `no_fuel`; the last 200 arrivals, departures and stops with cargo, and per train and station arrivals, average lap and stay |
| `power_history` | both | per network over a window (up to six hours) or `since_tick`: satisfaction min, average and last, short samples, production and demand min, average and max, from the mod's own once-a-second samples (ten minutes) and minute rows (six hours), with the `resolution` used |
| `map_render` | both | a text map of an area of at most 64 x 64 tiles, two characters a tile, with axes, legend and numbered machines; `layers` adds terrain (liquid, cliffs, trees, rocks) and resources (amount levels, exact amounts in the JSON, also under buildings) |
| `can_place`, `find_placement` | both | placement checks anywhere charted, on any surface (`surface`), with surface conditions; `find_placement` lists candidates nearest first (a drill's with its `resource_coverage`), and its `fluid` picks the liquid an offshore pump pumps |
| `production_requirements`, `progression_status`, `describe_prototype`, `search_prototypes` | both | recipe arithmetic with each raw material's `roots` (planet and how it is gathered), `unobtainable` and, with `planet`, `surface_limited` recipes; research; prototypes (power in kW, pole reach, the same-named recipe, `did_you_mean` for an unknown name) and a search for exact names by word or English title |
| `plan_status` | both | one exact plan with its queued, started and finished ticks, optionally waiting up to 25 s; a summary row for the last 100 ended plans |
| `get_items` | full | fetch, craft or gather `count` of an item |
| `queue_plan`, `run_plan` | full | 1-200 plan steps; `queue_plan` returns at once |
| `walk_to`, `mine`, `pickup_items`, `place_entity`, `craft_items`, `insert_items`, `extract_items`, `set_recipe`, `rotate_entity`, `build_plan`, `start_research` | full | single physical actions |
| `move_entity`, `explore`, `build_ghosts`, `deconstruct_area`, `upgrade_area`, `copy_settings` | full | one-step plans: move a building with its contents, scout and chart, build ghosts by hand, clear or upgrade an area, copy settings |
| `wire_poles` | full | a copper wire strung between two standing poles, or taken down; the body walks to both |
| `set_train_schedule` | full | a train's records, wait conditions, interrupts, group, automatic or manual mode and the record to head for; in the plan queue, without walking, read back |
| `couple_rolling_stock` | full | couple a car to its neighbours or uncouple it; the body walks there |
| `configure_entity` | full | inserter filters, mode and stack size, splitter priorities and filter, chest slot limit or storage filter, asteroid collector filters, silo `auto_requests`, a train stop's `station` name, trains limit and priority; walks there (with `platform`: at once, no body), changes only what is named, reads back |
| `set_requests` | full | requests of a requester or buffer chest or a landing pad (`merge`, `set`, `remove`), or of a platform hub (`target: {platform}`, at once, with `import_from`), or the body's own personal requests and `trash` (`target: "character"`, at once, after logistic robotics); only robots and platforms deliver, `network: null` when no roboport covers a chest |
| `create_platform` | full | register a space platform over the body's planet, at once; it waits for its starter pack |
| `launch_rocket` | full | load a ready rocket with cargo (items, or `"requests"`: what the hub still lacks) and launch it to a platform; a waiting one needs its starter pack in cargo |
| `set_platform_route` | full | set a platform's stops (unlocked locations, each with the game's wait conditions), `go_to` a stop or `paused`, at once and without the body; reads the schedule back |
| `travel` | full | queue the body's trip to another surface and return: up by the next ready rocket to a platform in orbit (`via_silo`), or from aboard down to the planet the platform reaches (`max_wait_minutes`, default 60); pilot only, never in a package |
| `blueprint_capture`, `blueprint_create`, `blueprint_delete` | full | store a blueprint from own buildings or a layout; delete one |
| `cancel_plan` | full | cancel one of the pilot's own queued or running plans (never a package, upkeep or research); a launch or landing under way finishes |
| `stop` | full | supervisor-only emergency cancellation |

Plan steps are `walk_to`, `mine`, `pickup_items`, `place_entity`,
`craft_items`, `insert_items`, `extract_items`, `set_recipe`, `rotate_entity`,
`inspect_entities`, `wait_for_item`, `wait_for_research`, `get_items`,
`build_layout`, `explore`, `move_entity`, `blueprint_place`,
`build_ghosts`, `deconstruct_area`, `upgrade_area`, `copy_settings`,
`configure_entity`, `wire_poles`, `train_schedule`, `couple_rolling_stock`,
`place_tiles`, `set_requests`, `create_platform`,
`launch_rocket`, `set_platform_route`, `travel`, `equip` and `flush_fluid`;
`equip` (wear armor, fit or remove equipment from the inventory) and
`flush_fluid` (empty a pipe, pump or tank system; the fluid is destroyed) are
plan steps only. `extract_items` and `insert_items` take an optional
`inventory` (`output`, `input`, `fuel`, `burnt_result`, `modules`, `trash`,
`main`, `robots`, `material`, `rocket`); without it they behave as before. Steps
with `platform` (`set_recipe`, `configure_entity`, `build_layout`,
`blueprint_place`, `deconstruct_area`, and `set_requests` on a hub) and
`create_platform` and `set_platform_route` act on a space platform without
the body, when the FIFO reaches them, without walking; the direct `set_recipe`, `configure_entity` and
`set_requests` tools with a platform, and `create_platform`, answer at once
over one RPC. A build
package may also start with `blueprint_capture` steps, which the bridge makes
before it queues the rest (after its `after_package_id` plan has ended).
`queue_plan` and `run_plan` take `surface`: positions are on the body's
surface, after a `travel` step on its destination, or on the surface named; a
step that starts on another surface fails `SURFACE_MISMATCH`.
`craft_items` does not hold the body unless `wait_for_completion` is true; a
later step that needs the item waits for it. Plans are sequential and nontransactional:
completed steps stay committed. `after_plan_id` runs a plan only after that
plan completes; a chained successor is cancelled when its predecessor fails.
`mine` accepts an optional `expected_name` and `observed_tick`. A plan step
saved by release 0.20 as `validate_factory_component` completes as a no-op with
code `REMOVED_ACTION`.

`pickup_items` takes one ground stack through native picking, or `count` items
from a plain transport belt tile as an exact conserved transfer (the body
within `item_pickup_distance` of the belt's centre and room for the whole
count, or an honest refusal, never a partial spill). A hand-mining result adds
`drill_produced: true` when own drills already mine that resource.
Every cancel names its `origin` (the tool, and the role its MCP process was
started with: `factorio-codex mcp --role pilot|strategist|supervisor`) in
`activity_log` and the server log. Packages written before an emergency stop stay held until
The strategist rewrites the ledger; nothing else holds them but a human hold.

## Run recorder

Start the foreground recorder immediately before gameplay begins. It takes a
native baseline before printing `GO`, records resources and factory context
every five minutes of wall time, and runs the thought feed. Stop it with
Ctrl-C at the run boundary; that captures one final sample and closes the
manifest.

SIGINT (Ctrl-C) and SIGTERM request orderly finalization: wait for the `FINISH`
receipt before treating the manifest as closed. SIGKILL, a machine crash, or
other uncatchable process loss cannot finalize it. A missing `FINISH` alone
does not establish why a recorder disappeared.

```sh
factorio-codex runs record --ledger <run-dir>/operations.json \
  --variant guidance-v3 --change "the mod does the chores" --kind debug \
  --pilot-rollout <pilot rollout.jsonl> --strategist-rollout <strategist rollout.jsonl>
factorio-codex runs mark-assisted <run-id> --reason "supervisor teleport recovery"
factorio-codex runs compare <baseline-run-id> <candidate-run-id>
```

After recorder loss, an unfinished **debug** recording can continue in the
same foreground recorder:

```sh
factorio-codex runs continue <run-id> --ledger <run-dir>/operations.json \
  --pilot-rollout <pilot rollout.jsonl> --strategist-rollout <strategist rollout.jsonl>
```

The ledger must identify the original run exactly, the manifest must still
say `recording` with no end time, and the companion, mod and Factorio versions
must match the recorded versions. Keep the same live factory and original
body-time window; a save rollback or a changed window is rejected when the
snapshot can establish it. This command requires Linux `flock` (util-linux).
It prevents simultaneous recorder writers, including after an uncatchable
loss, without a recorder service. Ordinary `runs record` still refuses an
existing store. Finished, explicitly interrupted, and benchmark runs cannot
continue; a recording gap never becomes scored benchmark evidence.

Continuation prints `CONTINUE`, never another `GO`, retains the original
baseline and elapsed-time origin, and appends a current `continuation` sample.
An event identifies the last record, last successful observation, resumption
boundary, and missed five-minute checkpoint slots. Those slots remain missing;
the next checkpoint uses the original schedule. Existing valid evidence stays
intact. An invalid unterminated trailing JSON record is preserved verbatim in
a sibling `.truncated-*` file before its incomplete tail is removed. Complete
corrupt records and invalid schemas fail without changing stored evidence.

The thought feed archives available current rollout history since the original
start, subtracting already persisted occurrences, without replaying it into
the game. Recovered thoughts have `said_at: null`; existing acknowledgements
remain intact. Retired, unavailable or untimestamped rollout evidence may be
missing, and a reply lost before archival cannot prove game acceptance. The
continuation event records current source availability and these coverage
limits. Final role timing summaries explicitly cover only lines observed live
after continuation, with earlier summaries retained in continuation events if
present. They are not whole-run timing totals.

`runs interrupt <run-id> --reason <text>` instead closes an abandoned recording
after supervisor reconciliation; it does not resume observation or stop the
game. A mod upgrade or a new recording follows the supervised stop/upgrade and
new-run procedure in [live validation](docs/LIVE-VALIDATION.md), with a new run
identity and baseline. Continuation neither releases role goals nor authorizes
gameplay, and must not substitute for that procedure.

Records live under `~/.local/share/factorio-codex/runs/`. Samples count lines,
running, self-sustaining and hand-fed lines from the mod. Debug and assisted
runs remain available for descriptive comparison but are excluded from an
automatic benchmark verdict. Debug runs continue past `GO+20m` to their
assigned milestone unless the owner stops them; Candidate B and R1-R7 remain
historical evidence in [agent play performance](docs/AGENT-PLAY-PERFORMANCE.md).

## Timelapse

For a video of the run, start a 4K timelapse with
`factorio-codex server timelapse start <folder>` (`status`, `stop`), which
sends the mod's `timelapse` RPC over RCON. It is output
only: no MCP tool reads or starts it, and no image reaches the bots. Every five
game seconds the Codex client renders a 3840x2160 JPG (`take_screenshot` with
`by_player`; the headless server renders nothing) into
its `script-output/timelapse/<folder>/frame_NNNNNN_t<tick>.jpg`. The camera frames the largest cluster
of production machines on Nauvis, ignores outposts and long lines, and only
zooms out (from 1 to 0.25) as that cluster grows; the first rocket launch on
Nauvis is caught every four ticks close on the silo, then a short pull-back
ends the capture. On a Windows client prepared by
`scripts/launch-native-client.ps1`, `scripts/timelapse-video.ps1 -Run <folder>`
joins the frames into an HEVC video with ffmpeg's NVIDIA encoder (`hevc_nvenc`) (`-Every 2` doubles the speed, `-SkipIdle`
drops unchanged frames). Each frame shows the time since the first frame as
HH:MM:SS, from its tick, at a fixed top-left spot in a monospace font
(`-NoClock` leaves it out). `-Captions <file.json>` takes a list of
`{"from": "H:MM:SS", "to": "H:MM:SS", "text": "..."}` on that clock and draws
each caption on the frames in its range, wrapped to two centred lines at the
bottom; that video is written as `<folder>-timelapse-captions.mp4`, so the plain
video and the frames are kept. `-Music a.ogg,b.ogg` plays audio files in order
with 3 s crossfades, trimmed to the video with a 4 s fade-out and
loudness-normalised (the name gains `-music`). Use only music you may publish;
never commit or redistribute game audio files.
On Linux or macOS, `scripts/timelapse-video.sh <frames-dir>` does the same
with libx265 (`--x264` for H.264), taking `--every`, `--skip-idle`,
`--no-clock`, `--captions`, `--music`, `--fps` and `--out`.

## Verification

```sh
npm ci && npm ls --all
npm run typecheck && npm run build && npm test
npm run test:mcp && npm run test:mcp:built -w companion
npm run package:mod
```

See [live validation](docs/LIVE-VALIDATION.md) for the Factorio-only acceptance
run and [UPSTREAM.md](UPSTREAM.md) for provenance.
