import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";

// English names and descriptions of prototypes, from the game's own
// `factorio --dump-prototype-locale` (<kind>-locale.json, each
// {names, descriptions}). The running mod has only locale keys: turning them
// into text needs a connected player, and the server body has none. Without
// the directory, answers carry no titles and search matches names only.
type Table = { names: Record<string, string>; descriptions: Record<string, string> };
type Row = Record<string, unknown>;
const KINDS = ["item", "entity", "recipe", "fluid", "technology"] as const;
type Kind = typeof KINDS[number];
const MAX_INCLUDE = 50;

export type PrototypeLocale = {
  title(kind: Kind, name: string): string | undefined;
  description(kind: Kind, name: string): string | undefined;
  /** Names whose English title holds every word of the query. */
  search(query: string, kind?: string): string[];
};

const words = (text: string) => text.toLowerCase().match(/[a-z0-9]+/g) ?? [];

export function loadPrototypeLocale(dir: string | undefined): PrototypeLocale | undefined {
  if (!dir) return undefined;
  const tables = new Map<Kind, Table>();
  for (const kind of KINDS) {
    const file = join(dir, `${kind}-locale.json`);
    if (!existsSync(file)) continue;
    const data = JSON.parse(readFileSync(file, "utf8")) as Partial<Table>;
    tables.set(kind, { names: data.names ?? {}, descriptions: data.descriptions ?? {} });
  }
  if (tables.size === 0) return undefined;
  const own = (record: Record<string, string> | undefined, name: string) =>
    record && Object.hasOwn(record, name) ? record[name] : undefined;
  return {
    title: (kind, name) => own(tables.get(kind)?.names, name),
    description: (kind, name) => own(tables.get(kind)?.descriptions, name),
    search(query, kind) {
      const wanted = words(query);
      if (wanted.length === 0) return [];
      const found = new Set<string>();
      for (const [tableKind, table] of tables) {
        if (kind && kind !== "any" && kind !== tableKind) continue;
        for (const [name, title] of Object.entries(table.names)) {
          const have = words(title);
          if (wanted.every(word => have.some(part => part.includes(word)))) found.add(name);
          if (found.size >= MAX_INCLUDE) return [...found];
        }
      }
      return [...found];
    },
  };
}

let cached: { dir: string | undefined; locale: PrototypeLocale | undefined } | undefined;
/** The locale named by FACTORIO_PROTOTYPE_LOCALE_DIR, read once. */
export function prototypeLocale(): PrototypeLocale | undefined {
  const dir = process.env.FACTORIO_PROTOTYPE_LOCALE_DIR;
  if (!cached || cached.dir !== dir) cached = { dir, locale: loadPrototypeLocale(dir) };
  return cached.locale;
}

const isKind = (value: unknown): value is Kind => KINDS.includes(value as Kind);

// The kind and name whose locale a describe_prototype row takes: a building
// its entity (else the item placing it), anything else its own name.
function titled(locale: PrototypeLocale, row: Row, name: string) {
  const kind = row.kind;
  if (kind === "entity") {
    const entity = typeof row.entity === "string" ? row.entity : name;
    const item = typeof row.placed_by_item === "string" ? row.placed_by_item : undefined;
    return { title: locale.title("entity", entity) ?? (item && locale.title("item", item)),
      description: locale.description("entity", entity) ?? (item && locale.description("item", item)) };
  }
  if (!isKind(kind)) return {};
  return { title: locale.title(kind, name), description: locale.description(kind, name) };
}

/** describe_prototype rows with their English title and description. */
export function localiseDescribe(value: unknown, locale = prototypeLocale()): unknown {
  if (!locale || !value || typeof value !== "object") return value;
  const out: Row = {};
  for (const [key, row] of Object.entries(value as Row)) {
    if (!row || typeof row !== "object") { out[key] = row; continue; }
    const name = key.includes(":") ? key.slice(key.indexOf(":") + 1) : key;
    const { title, description } = titled(locale, row as Row, name);
    out[key] = { ...(title ? { title } : {}), ...(description ? { description } : {}), ...(row as Row) };
  }
  return out;
}

/** search_prototypes matches (Lua's empty table as []) with their English title. */
export function localiseSearch(value: unknown, locale = prototypeLocale()): unknown {
  if (!value || typeof value !== "object") return value;
  const data = value as Row;
  if (!Array.isArray(data.matches)) return { ...data, matches: [] };
  if (!locale) return value;
  return { ...data, matches: data.matches.map((match: Row) => {
    const types = Array.isArray(match.types) ? match.types.filter(isKind) : [];
    const title = types.map(kind => locale.title(kind, String(match.name))).find(Boolean);
    return title ? { name: match.name, title, types: match.types } : match;
  }) };
}
