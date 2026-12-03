import { expect, it } from "vitest";
import { z } from "zod";
import { once } from "node:events";
import type { AddressInfo } from "node:net";
import { commands } from "../src/gameCommands.js";
import { GameOperations, gameHttp } from "../src/gameApi.js";
import { registerGameOperations } from "../src/mcp/server.js";
import { diagnoseConfig } from "../src/config.js";

it("maps every registered pilot operation to exactly one command", () => {
  const ops = new GameOperations();
  registerGameOperations(ops, async () => { throw Error("offline"); }, diagnoseConfig, "full", undefined, "pilot");
  expect(Object.values(commands).sort()).toEqual([...ops.entries.keys()].sort());
});
it("authenticates, validates, then invokes one operation per HTTP request", async () => {
  const ops = new GameOperations();
  let called = 0;
  ops.registerTool("plan_status", {inputSchema: z.object({plan_id:z.number().int()}).strict()}, async args => {
    called++;
    return {isError:false, structuredContent:args};
  });
  const api = gameHttp(ops, "example").listen(0,"127.0.0.1");
  try {
    await once(api,"listening");
    const base = "http://127.0.0.1:" + (api.address() as AddressInfo).port;
    const post = (body: string, token = "example", path = "/api/v1/plan/status") => fetch(base + path, {
      method:"POST", headers:{authorization:"Bearer " + token}, body
    });
    expect((await post("{}","invalid")).status).toBe(401);
    expect((await post("{}","example","/mcp")).status).toBe(404);
    expect((await post("{}")).status).toBe(400);
    expect(await (await post('{"plan_id":9}')).json()).toEqual({plan_id:9});
    expect(called).toBe(1);
  } finally { api.close(); }
});
