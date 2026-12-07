import { afterEach, describe, expect, it, vi } from "vitest";
import type { Bridge } from "../src/bridge.js";
import { READ_ONLY_TOOLS, registerMcpTools } from "../src/mcp/server.js";
import { normalizeBeltGraph, normalizeCanPlace, normalizeMapRender, normalizePowerGraph, normalizePowerHistory, normalizePowerRemoval } from "../src/mcp/toolPayloads.js";
import { planSummary } from "../src/gameCliOutput.js";
import { planStepSchema } from "../src/mcp/runPlan.js";
import { gameClient, mapText } from "../src/gameClient.js";
import { JOB_METHODS, RPC_METHODS } from "../src/protocol/contract.js";

const validConfig = () => ({ ok: true, config: { factorioUserDir: "/factorio", rcon: { host: "127.0.0.1", port: 19015, password: "secret" } } } as const);
const TOOLS = ["belt_graph", "power_graph", "power_removal", "map_render", "power_history"] as const;

function register(value: unknown = {}) {
  const handlers: Record<string, (args: any, extra?: any) => Promise<any>> = {};
  const schemas: Record<string, any> = {};
  const call = vi.fn(async () => value);
  registerMcpTools({ registerTool(name: string, config: any, handler: any) { handlers[name] = handler; schemas[name] = config.inputSchema; } },
    async () => ({ call } as unknown as Bridge), validConfig, "read-only");
  return { handlers, schemas, call };
}

describe("belt, power and map reads", () => {
  afterEach(() => vi.restoreAllMocks());

  it("are read-only RPCs of the same name, jobs but for power_history", () => {
    for (const tool of TOOLS) {
      expect(READ_ONLY_TOOLS).toContain(tool);
      expect(RPC_METHODS).toContain(tool);
      if (tool !== "power_history") expect(JOB_METHODS).toContain(tool);
    }
    expect(JOB_METHODS).not.toContain("power_history");
  });

  it("forward exact payloads with their defaults", async () => {
    const { handlers, schemas, call } = register();
    await handlers.belt_graph!(schemas.belt_graph.parse({ position: { x: 1.5, y: 2.5 } }));
    expect(call).toHaveBeenLastCalledWith("belt_graph", { position: { x: 1.5, y: 2.5 }, direction: "down", max_belts: 400 }, undefined);
    await handlers.belt_graph!({ position: { x: 1.5, y: 2.5 }, direction: "both", max_belts: 1000, surface: "vulcanus" });
    expect(call).toHaveBeenLastCalledWith("belt_graph", { position: { x: 1.5, y: 2.5 }, direction: "both", max_belts: 1000, surface: "vulcanus" }, undefined);
    const area = { left_top: { x: 0, y: 0 }, right_bottom: { x: 32, y: 32 } };
    await handlers.power_graph!({ area });
    expect(call).toHaveBeenLastCalledWith("power_graph", { area }, undefined);
    await handlers.power_removal!({ area, name: "small-electric-pole" });
    expect(call).toHaveBeenLastCalledWith("power_removal", { area, name: "small-electric-pole" }, undefined);
    await handlers.power_removal!({ positions: [{ x: 3.5, y: 4.5 }] });
    expect(call).toHaveBeenLastCalledWith("power_removal", { positions: [{ x: 3.5, y: 4.5 }] }, undefined);
    await handlers.map_render!({ area });
    expect(call).toHaveBeenLastCalledWith("map_render", { area }, undefined);
    await handlers.map_render!(schemas.map_render.parse({ area, layers: ["entities", "terrain", "resources"] }));
    expect(call).toHaveBeenLastCalledWith("map_render", { area, layers: ["entities", "terrain", "resources"] }, undefined);
    await handlers.power_history!(schemas.power_history.parse({ window_ticks: 3600 }));
    expect(call).toHaveBeenLastCalledWith("power_history", { window_ticks: 3600 }, undefined);
    await handlers.power_history!(schemas.power_history.parse({}));
    expect(call).toHaveBeenLastCalledWith("power_history", {}, undefined);
    await handlers.power_history!(schemas.power_history.parse({ since_tick: 120_000, network_id: 4 }));
    expect(call).toHaveBeenLastCalledWith("power_history", { since_tick: 120_000, network_id: 4 }, undefined);
    await handlers.power_history!(schemas.power_history.parse({ window_ticks: 1_296_000 }));
    expect(call).toHaveBeenLastCalledWith("power_history", { window_ticks: 1_296_000 }, undefined);
  });

  it("refuse malformed input before any RPC", async () => {
    const { schemas } = register();
    const area = { left_top: { x: 0, y: 0 }, right_bottom: { x: 8, y: 8 } };
    expect(schemas.belt_graph.safeParse({ position: { x: 0, y: 0 }, direction: "sideways" }).success).toBe(false);
    expect(schemas.belt_graph.safeParse({ position: { x: 0, y: 0 }, max_belts: 1001 }).success).toBe(false);
    expect(schemas.power_graph.safeParse({ area, positions: [{ x: 1, y: 1 }] }).success).toBe(false);
    expect(schemas.power_graph.safeParse({}).success).toBe(false);
    expect(schemas.power_removal.safeParse({ positions: [{ x: 1, y: 1 }], name: "small-electric-pole" }).success).toBe(false);
    expect(schemas.power_removal.safeParse({ positions: Array(65).fill({ x: 1, y: 1 }) }).success).toBe(false);
    expect(schemas.map_render.safeParse({}).success).toBe(false);
    expect(schemas.map_render.safeParse({ area, layers: ["water"] }).success).toBe(false);
    expect(schemas.map_render.safeParse({ area, layers: [] }).success).toBe(false);
    expect(schemas.power_history.safeParse({ window_ticks: 59 }).success).toBe(false);
    expect(schemas.power_history.safeParse({ window_ticks: 1_296_001 }).success).toBe(false);
    expect(schemas.power_history.safeParse({ window_ticks: 3600, since_tick: 0 }).success).toBe(false);
    expect(schemas.power_history.safeParse({ since_tick: -1 }).success).toBe(false);
    expect(schemas.power_history.safeParse({ since_tick: 1.5 }).success).toBe(false);
  });

  it("turn Lua's empty tables into arrays and objects", () => {
    const belt = normalizeBeltGraph({ nodes: [{ id: 1, lanes: { left: [], right: { coal: 2 } } }], edges: {}, sources: {}, consumers: {}, ends: [1], heads: {} });
    expect(belt).toMatchObject({ nodes: [{ lanes: { left: {}, right: { coal: 2 } } }], edges: [], sources: [], consumers: [], heads: [] });
    const power = normalizePowerGraph({ poles: [{ i: 1, wires: {} }], networks: [{ id: 3, generators: [] }], unpowered: {} });
    expect(power).toMatchObject({ poles: [{ wires: [] }], networks: [{ generators: {} }], unpowered: [] });
    const removal = normalizePowerRemoval({ removed: [{ name: "small-electric-pole" }], pieces: {}, cut_off_poles: {}, consumers_losing_power: {}, losing_by_name: [], networks_before: {} });
    expect(removal).toMatchObject({ pieces: [], cut_off_poles: [], consumers_losing_power: [], losing_by_name: {}, networks_before: [] });
    expect(normalizeMapRender({ lines: ["x"], machines: {}, legend: [] })).toMatchObject({ lines: ["x"], machines: [], legend: {} });
    const layered = normalizeMapRender({ lines: [], machines: {}, legend: {}, layers: ["terrain", "resources"],
      resources: [{ name: "coal", runs: [{ x: 1, y: 2, amounts: [5, 6] }] }, { name: "stone", runs: {} }],
      terrain: { liquid: { tiles: 0, names: [], runs: {} }, cliffs: { count: 0, positions: {} }, trees: 0, rocks: 0 } });
    expect(layered).toMatchObject({ layers: ["terrain", "resources"], resources: [{ runs: [{ amounts: [5, 6] }] }, { runs: [] }],
      terrain: { liquid: { names: {}, runs: [] }, cliffs: { positions: [] } } });
    expect(normalizeMapRender({ lines: [], legend: {} }).resources).toBeUndefined();
    const wired = normalizePowerGraph({ poles: [{ i: 1, wires: [{ i: 2, name: "medium-electric-pole", position: { x: 9.5, y: 0.5 } },
      { name: "small-electric-pole", position: { x: 20.5, y: 0.5 }, outside: true, network: 4 }], boundary: true }], networks: [] });
    expect(wired.poles[0].wires[1]).toEqual({ name: "small-electric-pole", position: { x: 20.5, y: 0.5 }, outside: true, network: 4 });
    expect(normalizePowerHistory({ networks: {}, window_ticks: 600 })).toEqual({ networks: [], window_ticks: 600 });
  });

  it("keep the direction the game will build in can_place, with its warning", () => {
    const value = normalizeCanPlace({ results: [{ can_place: true, direction: 4,
      direction_warning: { requested: 12, will_face: 4, directions: [0, 4], note: "faces only 0, 4" } }, { can_place: true }] },
    [{ name: "steam-engine", x: 1.5, y: 2.5, direction: 12 }, { name: "inserter", x: 4.5, y: 4.5, direction: 8 }]);
    expect(value.results[0]).toMatchObject({ item: "steam-engine", direction: 4, direction_warning: { requested: 12, will_face: 4 } });
    expect(value.results[1].direction).toBe(8);
  });

  it("strings a wire between two poles as a one-step plan, also a plan step", async () => {
    const handlers: Record<string, (args: any, extra?: any) => Promise<any>> = {};
    const schemas: Record<string, any> = {};
    const call = vi.fn(async (method: string) => method === "queue_plan" ? { plan_id: 5, tick: 1 }
      : method === "plan_status" ? { plan_id: 5, status: "completed", outcomes: [{ step: 1, action: "wire_poles", status: "completed" }] } : {});
    registerMcpTools({ registerTool(name: string, config: any, handler: any) { handlers[name] = handler; schemas[name] = config.inputSchema; } },
      async () => ({ call } as unknown as Bridge), validConfig, "full", undefined, "pilot");
    const wire = { from: { x: 0.5, y: 0.5 }, to: { x: 8.5, y: 0.5 } };
    await handlers.wire_poles!(schemas.wire_poles.parse(wire));
    expect(call).toHaveBeenCalledWith("queue_plan", expect.objectContaining({ steps: [{ action: "wire_poles", ...wire }] }));
    await handlers.wire_poles!(schemas.wire_poles.parse({ ...wire, remove: true }));
    expect(call).toHaveBeenCalledWith("queue_plan", expect.objectContaining({ steps: [{ action: "wire_poles", ...wire, remove: true }] }));
    expect(schemas.wire_poles.safeParse({ from: wire.from }).success).toBe(false);
    expect(planStepSchema.safeParse({ action: "wire_poles", ...wire }).success).toBe(true);
    expect(READ_ONLY_TOOLS).not.toContain("wire_poles" as never);
  });

  it("summarise a plan's ticks for plan wait, also from a pruned plan's summary row", () => {
    expect(planSummary({ plan_id: 4, status: "completed", queued_tick: 10, started_tick: 12, finished_tick: 90, completed_steps: 1,
      total_steps: 1, outcomes: [] })).toMatchObject({ queued_tick: 10, started_tick: 12, finished_tick: 90, first_failure: null });
    expect(planSummary({ plan_id: 4, status: "failed", summary_only: true, queued_tick: 1, started_tick: 2, finished_tick: 3, outcomes: {},
      failure: { step: 2, action: "mine", code: "NO_ENTITY", error: "nothing there" } }))
      .toMatchObject({ summary_only: true, finished_tick: 3, first_failure: { step: 2, action: "mine", code: "NO_ENTITY", error: "nothing there" } });
  });

  it("print a map as text with its legend", () => {
    const text = mapText({ lines: ["x      0", "     y 0 1 ", "     0 > i>"], legend: { "> ": "belt moving east: transport-belt",
      "i>": "underground belt entrance (then its direction): underground-belt" }, omitted_machines: 3 });
    expect(text.split("\n")).toEqual(["x      0", "     y 0 1 ", "     0 > i>", "", "Legend:",
      "  >    belt moving east: transport-belt", "  i>   underground belt entrance (then its direction): underground-belt",
      "(3 more machines not listed)"]);
    const layered = mapText({ lines: ["     0 k3"], legend: {}, resources: [{ name: "coal", glyph: "k", tiles: 6, amount: 48650, covered: 4 }],
      terrain: { liquid: { tiles: 3, covered: 0 }, cliffs: { count: 1 }, trees: 2, rocks: 1 } });
    expect(layered).toContain("Resources (exact amounts per tile in the JSON):\n  k    coal: 6 tiles, 48650 in all, 4 tiles under buildings");
    expect(layered).toContain("Terrain:\n  liquid 3 tiles, cliffs 1, trees 2, rocks 1");
  });

  it("have offline help in the CLI groups", async () => {
    const out: string[] = [];
    vi.spyOn(console, "log").mockImplementation((line: unknown) => { out.push(String(line)); });
    await gameClient(["power", "--help"]);
    expect(out.join("\n")).toMatch(/power graph {2}.*\npower removal {2}.*\npower history {2}.*\npower wire {2}.*/);
    out.length = 0;
    await gameClient(["power", "wire", "--help"]);
    expect(out.join("\n")).toContain("--from <object> (required)");
    expect(out.join("\n")).toContain("--remove <boolean>");
    out.length = 0;
    await gameClient(["map", "render", "--help"]);
    expect(out.join("\n")).toContain("--layers <string[]>");
    out.length = 0;
    await gameClient(["map", "render", "--help"]);
    expect(out[0]!.startsWith("Usage: factorio-codex map render [options]\nDraw a text map")).toBe(true);
    expect(out.join("\n")).toContain("--area <object> (required)");
    expect(out.join("\n")).toContain("--text");
    out.length = 0;
    await gameClient(["belt", "graph", "--help", "--full"]);
    expect(out.join("\n")).toContain("splitter_input and splitter_output");
    expect(out.join("\n")).toContain("--direction <up|down|both>");
  });
});
