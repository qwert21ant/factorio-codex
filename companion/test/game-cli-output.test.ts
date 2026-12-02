import { describe, expect, it } from "vitest";
import { schemaView, toolError } from "../src/gameCliOutput.js";

describe("CLI output", () => {
  it("keeps the first failed step and excludes the large build log", () => {
    const data = { plan_id: 9, status: "failed", completed_steps: 1, total_steps: 2,
      outcomes: [{ status: "completed", result: { placed: Array(500).fill("belt") } },
        { step: 2, action: "build_layout", status: "failed", code: "BLOCKED", error: "blocked at (1, 2)" }] };
    const error = toolError(data);
    expect(error).toMatchObject({ first_failure: { step: 2, code: "BLOCKED", error: "blocked at (1, 2)" } });
    expect(JSON.stringify(error)).not.toContain("placed");
  });
  it("bounds unstructured validation messages", () => {
    expect(JSON.stringify(toolError({ content: [{ type: "text", text: "invalid field ".repeat(5000) }] })).length).toBeLessThan(400);
  });
  it("selects the exact action schema and keeps full schema retrieval available", () => {
    const step = { properties: { action: { const: "walk_to" }, x: { type: "number" } } };
    const schema = { properties: { steps: { items: { oneOf: [step] } } } };
    expect(schemaView(schema)).toMatchObject({ properties: { steps: { actions: ["walk_to"] } } });
    expect(schemaView(schema, "walk_to")).toEqual(step);
    expect(schemaView(schema, undefined, true)).toEqual(schema);
    expect(() => schemaView(schema, "other")).toThrow("Unknown step action");
  });
});
