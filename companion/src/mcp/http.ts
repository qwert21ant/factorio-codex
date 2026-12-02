import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { createHash, timingSafeEqual } from "node:crypto";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";

const digest = (value: string) => createHash("sha256").update(value).digest();

// Stateless MCP transports belong to a single request; the game bridge and
// writer generation are owned by the process and shared between transports.
export async function serveHttp(makeServer: () => McpServer) {
  const file = process.env.FACTORIO_MCP_TOKEN_FILE;
  if (!file) throw new Error("Set FACTORIO_MCP_TOKEN_FILE to the bearer token file");
  const token = readFileSync(file, "utf8").trim();
  if (!token) throw new Error("Empty MCP bearer token");
  const expected = digest("Bearer " + token);
  const listener = createServer(async (req, res) => {
    if (req.url !== "/mcp") { res.writeHead(404).end(); return; }
    if (req.headers.origin !== undefined) { res.writeHead(403).end(); return; }
    if (!timingSafeEqual(expected, digest(req.headers.authorization ?? ""))) {
      res.writeHead(401, { "WWW-Authenticate": "Bearer" }).end(); return;
    }
    if (req.method !== "POST") { res.writeHead(405, { Allow: "POST" }).end(); return; }
    const server = makeServer();
    try {
      const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
      res.once("close", () => { void server.close().catch(() => {}); });
      await server.connect(transport);
      await transport.handleRequest(req, res);
    } catch {
      if (!res.headersSent) res.writeHead(500);
      res.end();
    }
  });
  listener.listen(Number(process.env.FACTORIO_MCP_PORT ?? 8081), process.env.FACTORIO_MCP_HOST ?? "127.0.0.1");
}
