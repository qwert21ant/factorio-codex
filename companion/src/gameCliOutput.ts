type Fields = Record<string, unknown>;

function fields(value: unknown): Fields {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Fields : {};
}

export function shortText(value: unknown, limit = 320): string | undefined {
  if (typeof value !== "string") return undefined;
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > limit ? text.slice(0, limit - 1) + "…" : text;
}

export function planSummary(data: Fields, full = false) {
  const failed = Array.isArray(data.outcomes) ? data.outcomes.find(row => row?.status !== "completed")
    : data.summary_only === true && data.failure && typeof data.failure === "object" ? data.failure as Fields : undefined;
  return { plan_id: data.plan_id, status: shortText(data.status), queued_tick: data.queued_tick, started_tick: data.started_tick,
    finished_tick: data.finished_tick, completed_steps: data.completed_steps,
    total_steps: data.total_steps, ...(data.summary_only === true ? { summary_only: true } : {}), first_failure: failed ? (full ? failed : {
      step: failed.step, action: shortText(failed.action, 80), code: shortText(failed.code ?? failed.result?.code, 80),
      error: shortText(failed.error ?? failed.result?.failed?.[0]?.reason),
    }) : null, summary: full ? data.summary : shortText(data.summary) };
}

export function toolError(data: Fields) {
  if (typeof data.plan_id === "number" && Array.isArray(data.outcomes)) return planSummary(data);
  const text = Array.isArray(data.content) ? data.content.find(row => row?.type === "text")?.text : undefined;
  return { status: shortText(data.status), code: shortText(data.code, 80), plan_id: data.plan_id,
    error: shortText(data.error) ?? shortText(data.detail) ?? shortText(data.summary) ?? shortText(text) ?? "Tool failed" };
}

export function schemaView(schema: Fields, action?: string, full = false): unknown {
  const properties = fields(schema.properties);
  const steps = fields(properties.steps);
  const variants = fields(steps.items).oneOf;
  if (Array.isArray(variants) && variants.length) {
    const actions = variants.map(v => fields(fields(fields(v).properties).action).const);
    if (actions.every(name => typeof name === "string")) {
      if (action) {
        const index = actions.indexOf(action);
        if (index < 0) throw new Error("Unknown step action: " + action);
        return variants[index];
      }
      if (!full) {
        const { items, ...stepLimits } = steps;
        return { required: schema.required, properties: { ...properties, steps: { ...stepLimits, actions } } };
      }
    }
  }
  if (action) throw new Error("This tool has no matching plan step schema");
  return schema;
}
