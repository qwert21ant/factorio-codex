import { afterEach, describe, expect, it, vi } from "vitest";
import type { Bridge } from "../src/bridge.js";
import { READ_ONLY_TOOLS, registerMcpTools } from "../src/mcp/server.js";
import { normalizeBeltGraph, normalizeMapRender, normalizePowerGraph, normalizePowerRemoval } from "../src/mcp/toolPayloads.js";
import { gameClient, mapText } from "../src/gameClient.js";
import { JOB_METHODS, RPC_METHODS } from "../src/protocol/contract.js";

const validConfig = () => ({ ok: true, config: { factorioUserDir: "/factorio", rcon: { host: "127.0.0.1", port: 19015, password: "secret" } } } as const);
const TOOLS = ["belt_graph", "power_graph", "power_removal", "map_render"] as const;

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

  it("are read-only job RPCs of the same name", () => {
    for (const tool of TOOLS) {
      expect(READ_ONLY_TOOLS).toContain(tool);
      expect(RPC_METHODS).toContain(tool);
      expect(JOB_METHODS).toContain(tool);
    }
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
  });

  it("turn Lua's empty tables into arrays and objects", () => {
    const belt = normalizeBeltGraph({ nodes: [{ id: 1, lanes: { left: [], right: { coal: 2 } } }], edges: {}, sources: {}, consumers: {}, ends: [1], heads: {} });
    expect(belt).toMatchObject({ nodes: [{ lanes: { left: {}, right: { coal: 2 } } }], edges: [], sources: [], consumers: [], heads: [] });
    const power = normalizePowerGraph({ poles: [{ i: 1, wires: {} }], networks: [{ id: 3, generators: [] }], unpowered: {} });
    expect(power).toMatchObject({ poles: [{ wires: [] }], networks: [{ generators: {} }], unpowered: [] });
    const removal = normalizePowerRemoval({ removed: [{ name: "small-electric-pole" }], pieces: {}, cut_off_poles: {}, consumers_losing_power: {}, losing_by_name: [], networks_before: {} });
    expect(removal).toMatchObject({ pieces: [], cut_off_poles: [], consumers_losing_power: [], losing_by_name: {}, networks_before: [] });
    expect(normalizeMapRender({ lines: ["x"], machines: {}, legend: [] })).toMatchObject({ lines: ["x"], machines: [], legend: {} });
  });

  it("print a map as text with its legend", () => {
    const text = mapText({ lines: ["x      0", "     y 0 1 ", "     0 > i>"], legend: { "> ": "belt moving east: transport-belt",
      "i>": "underground belt entrance (then its direction): underground-belt" }, omitted_machines: 3 });
    expect(text.split("\n")).toEqual(["x      0", "     y 0 1 ", "     0 > i>", "", "Legend:",
      "  >    belt moving east: transport-belt", "  i>   underground belt entrance (then its direction): underground-belt",
      "(3 more machines not listed)"]);
  });

  it("have offline help in the CLI groups", async () => {
    const out: string[] = [];
    vi.spyOn(console, "log").mockImplementation((line: unknown) => { out.push(String(line)); });
    await gameClient(["power", "--help"]);
    expect(out.join("\n")).toMatch(/power graph {2}.*\npower removal {2}.*/);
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
