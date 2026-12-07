// Direction names for the shell: the game API speaks defines.direction
// (16 ways, 0 north, 4 east, 8 south, 12 west), so the mod and the tools keep
// numbers. The CLI also takes the compass names in its input and adds the
// name beside every numeric direction in its JSON output.
export const DIRECTION_NAMES = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
  "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"] as const;

const NUMBER_OF: Record<string, number> = Object.fromEntries(DIRECTION_NAMES.map((name, i) => [name, i]));

/** The defines.direction number of a compass name (any case), or undefined. */
export function directionNumber(value: unknown): number | undefined {
  return typeof value === "string" ? NUMBER_OF[value.trim().toUpperCase()] : undefined;
}

export function directionName(value: unknown): string | undefined {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 && value < 16 ? DIRECTION_NAMES[value] : undefined;
}

/** A command-line value of a direction option: a name, a number, or for
 * `directions` a comma list or JSON array of either. Undefined when it is not
 * one, so the ordinary parser reports it. */
export function parseDirectionFlag(name: string, value: string): unknown {
  if (name === "direction") return directionNumber(value);
  if (name !== "directions" || value.startsWith("[")) return undefined;
  const parts = value.split(",").map(part => directionNumber(part) ?? (/^\d+$/.test(part.trim()) ? Number(part) : undefined));
  return parts.some(part => part === undefined) ? undefined : parts;
}

/** Names to numbers in place, at any depth: a string `direction` and the
 * strings of a `directions` array. Other values are left for validation. */
export function directionsToNumbers(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(directionsToNumbers);
  if (!value || typeof value !== "object") return value;
  const out: Record<string, unknown> = {};
  for (const [key, field] of Object.entries(value)) {
    if (key === "direction" && typeof field === "string") out[key] = directionNumber(field) ?? field;
    else if (key === "directions" && Array.isArray(field)) out[key] = field.map(item => directionNumber(item) ?? item);
    else out[key] = directionsToNumbers(field);
  }
  return out;
}

/** The output with `direction_name` beside every numeric `direction`. */
export function withDirectionNames(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(withDirectionNames);
  if (!value || typeof value !== "object") return value;
  const out: Record<string, unknown> = {};
  for (const [key, field] of Object.entries(value)) {
    out[key] = withDirectionNames(field);
    const name = key === "direction" ? directionName(field) : undefined;
    if (name !== undefined && !Object.hasOwn(value, "direction_name")) out.direction_name = name;
  }
  return out;
}
