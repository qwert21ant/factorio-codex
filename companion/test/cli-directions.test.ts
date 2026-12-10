import { afterEach, describe, expect, it, vi } from "vitest";
import { createServer, type Server } from "node:http";
import { once } from "node:events";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { AddressInfo } from "node:net";
import { directionsToNumbers, parseDirectionFlag, withDirectionNames } from "../src/cliDirections.js";
import { gameClient } from "../src/gameClient.js";

describe("CLI direction names", () => {
  it("reads compass names as defines.direction numbers, at any depth", () => {
    expect(parseDirectionFlag("direction", "NE")).toBe(2);
    expect(parseDirectionFlag("direction", "nnw")).toBe(15);
    expect(parseDirectionFlag("direction", "4")).toBeUndefined();
    expect(parseDirectionFlag("direction", "down")).toBeUndefined();
    expect(parseDirectionFlag("directions", "N,E,8")).toEqual([0, 4, 8]);
    expect(directionsToNumbers({ steps: [{ action: "place_entity", direction: "W" }, { action: "rotate_entity", direction: 4 }],
      directions: ["S", 12], trace: "up", belt: { direction: "down" } }))
      .toEqual({ steps: [{ action: "place_entity", direction: 12 }, { action: "rotate_entity", direction: 4 }],
        directions: [8, 12], trace: "up", belt: { direction: "down" } });
  });
  it("adds the name beside every numeric direction of an answer", () => {
    expect(withDirectionNames({ placed: [{ name: "inserter", direction: 12 }, { name: "rail", direction: 15 }], direction: "up" }))
      .toEqual({ placed: [{ name: "inserter", direction: 12, direction_name: "W" }, { name: "rail", direction: 15, direction_name: "NNW" }],
        direction: "up" });
  });
});

describe("CLI against a game API", () => {
  let server: Server | undefined;
  const bodies: Array<{ url?: string; body: any }> = [];
  async function serve(answer: (url: string, body: any) => unknown) {
    server = createServer(async (req, res) => {
      const chunks: Buffer[] = [];
      for await (const chunk of req) chunks.push(chunk);
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      bodies.push({ url: req.url, body });
      res.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify(answer(req.url ?? "", body)));
    });
    server.listen(0, "127.0.0.1");
    await once(server, "listening");
    const dir = mkdtempSync(join(tmpdir(), "fc-cli-"));
    writeFileSync(join(dir, "token"), "secret");
    vi.stubEnv("FACTORIO_API_URL", `http://127.0.0.1:${(server.address() as AddressInfo).port}/api/v1`);
    vi.stubEnv("FACTORIO_API_TOKEN_FILE", join(dir, "token"));
  }
  afterEach(() => { server?.close(); vi.unstubAllEnvs(); vi.restoreAllMocks(); bodies.length = 0; process.exitCode = undefined; });

  it("plan wait prints the plan status answer with its outcomes", async () => {
    const status = { plan_id: 7, status: "failed", terminal: true, completed_steps: 0, total_steps: 1,
      outcomes: [{ step: 1, action: "get_items", status: "partial", code: "SUPPLY_SHORTFALL" }] };
    await serve(() => status);
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    await gameClient(["plan", "wait", "7"]);
    expect(JSON.parse(log.mock.calls[0]![0])).toEqual(status);
    expect(bodies[0]).toMatchObject({ url: "/api/v1/plan/status", body: { plan_id: 7, wait_until: "terminal" } });
    expect(process.exitCode).toBe(2);
  });

  it("sends a direction name as its number and names directions in the answer", async () => {
    await serve(() => ({ status: "completed", direction: 4 }));
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    await gameClient(["entity", "rotate", "--x", "1.5", "--y", "2.5", "--direction", "E"]);
    expect(bodies[0]!.body).toEqual({ x: 1.5, y: 2.5, direction: 4 });
    expect(JSON.parse(log.mock.calls[0]![0])).toEqual({ status: "completed", direction: 4, direction_name: "E" });
  });

  it("takes the words a bot types without quotes or JSON", async () => {
    await serve(() => ({ ok: true }));
    vi.spyOn(console, "log").mockImplementation(() => {});
    await gameClient(["catalog", "search", "electronic", "circuit"]);
    await gameClient(["catalog", "describe", "iron-gear-wheel", "copper-cable", "--kind", "recipe"]);
    await gameClient(["catalog", "describe", "--names", "iron-gear-wheel", "--names", "copper-cable,small-lamp"]);
    await gameClient(["catalog", "describe", "--input", '{"names":["assembling-machine-2"]}']);
    expect(bodies.map(b => b.body)).toEqual([
      { query: "electronic circuit" },
      { names: ["iron-gear-wheel", "copper-cable"], kind: "recipe" },
      { names: ["iron-gear-wheel", "copper-cable", "small-lamp"] },
      { names: ["assembling-machine-2"] },
    ]);
  });

  it("reads map render's text switch from an input object", async () => {
    await serve(() => ({ lines: ["  -1 . ."], legend: {} }));
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    await gameClient(["map", "render", "--input", '{"area":{"left_top":{"x":0,"y":0},"right_bottom":{"x":2,"y":1}},"text":true}']);
    expect(bodies[0]!.body).toEqual({ area: { left_top: { x: 0, y: 0 }, right_bottom: { x: 2, y: 1 } } });
    expect(log.mock.calls[0]![0]).toContain("Legend:");
  });

  it("still refuses a second plan id", async () => {
    await expect(gameClient(["plan", "status", "7", "8"])).rejects.toThrow("Duplicate argument: plan_id");
  });
});
