import { vi } from "vitest";
import { FieldValue } from "firebase-admin/firestore";

const { minuteCheck, dailyCheck } = vi.hoisted(() => ({
  minuteCheck: vi.fn(async () => ({ ok: true, retryAfterMs: 0 })),
  dailyCheck: vi.fn(async () => ({ ok: true, retryAfterMs: 0 })),
}));

export { minuteCheck, dailyCheck };

vi.mock("@/lib/ratelimit", () => ({
  getRateLimiter: () => ({ check: minuteCheck }),
  getDailyRateLimiter: () => ({ check: dailyCheck }),
}));

type Data = Record<string, unknown>;
type Records = Map<string, Data>;
type Ref = { id: string; path: string };

export const records: Records = new Map();
let nextDocument = 0;
export const chunks: number[] = [];
export const deleted = new Set<string>();
export const deleteDocument = vi.fn(async (path: string) => { records.delete(path); });
export const transactions: Set<string>[] = [];
export const publicPlayer = { handle: "player", is_public: true, public_profile_version: 1, shadowbanned: false, locale: "en" };

export function resetSocial(...players: string[]) {
  records.clear();
  nextDocument = 0;
  deleted.clear();
  vi.clearAllMocks();
  chunks.length = 0;
  transactions.length = 0;
  for (const id of players) records.set(`users/${id}`, { ...publicPlayer, handle: id });
}

export function request(path: string, user?: string, body?: unknown, method = body ? "POST" : "GET") {
  return new Request("http://localhost/api/" + path, {
    method,
    headers: user ? { authorization: `Bearer ${user}` } : {},
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

export function params(id: string) {
  return { params: Promise.resolve({ id }) };
}

export const adminAuth = {
  verifyIdToken: vi.fn(async (value: string, checkRevoked = false) => {
    if (value === "invalid" || (checkRevoked && (value === "revoked" || deleted.has(value)))) {
      throw new Error("invalid token");
    }
    return { uid: value };
  }),
  getUser: vi.fn(async (uid: string) => {
    if (deleted.has(uid)) throw { code: "auth/user-not-found" };
    return { uid, disabled: false };
  }),
  deleteUser: vi.fn(async (uid: string) => { deleted.add(uid); }),
};

function snapshot(ref: Ref, value?: Data) {
  return { ref, id: ref.id, exists: value !== undefined, data: () => value };
}

class Query {
  private conditions: Array<(row: Data) => boolean> = [];
  private sortFields: Array<[string, string]> = [];
  private max?: number;
  private after?: string;

  constructor(private path: string) {}

  doc(id = "doc-" + ++nextDocument) {
    if (id.includes("/")) throw new Error("unexpected nested document path");
    const path = this.path + "/" + id;
    return {
      id, path,
      collection: (name: string) => new Query(path + "/" + name),
      get: async () => snapshot({ id, path }, records.get(path)),
      set: async (data: Data) => { records.set(path, data); },
      delete: () => deleteDocument(path),
    };
  }

  where(key: string, op: string, value: unknown) {
    if (op === "in" && key === "user_id") chunks.push((value as string[]).length);
    const query = new Query(this.path);
    query.conditions = [...this.conditions];
    query.conditions.push((row) => op === "in"
      ? (value as unknown[]).includes(row[key])
      : op === "!=" ? row[key] !== value : row[key] === value);
    return query;
  }

  orderBy(key: unknown, direction = "asc") {
    this.sortFields.push([typeof key === "string" ? key : "__name__", direction]);
    return this;
  }

  select() { return this; }
  startAfter(last: Ref | string) { this.after = typeof last === "string" ? last : last.id; return this; }
  async get() { return this.read(records); }
  limit(max: number) { this.max = max; return this; }

  read(source: Records) {
    const rows = [...source].filter(([path, value]) =>
      path.slice(0, path.lastIndexOf("/")) === this.path && this.conditions.every((check) => check(value)));
    rows.sort(([aPath, a], [bPath, b]) => {
      for (const [field, direction] of this.sortFields) {
        if (field === "__name__") return aPath.localeCompare(bPath);
        const diff = Number(a[field]) - Number(b[field]);
        if (diff) return direction === "asc" ? diff : -diff;
      }
      return 0;
    });
    const start = this.after ? rows.findIndex(([path]) => path === this.path + "/" + this.after) + 1 : 0;
    const docs = rows.slice(start, this.max === undefined ? undefined : start + this.max)
      .map(([path, value]) => snapshot(this.doc(path.slice(this.path.length + 1)), value));
    return { docs, size: docs.length, empty: !docs.length };
  }
}

// Retry conflicting document reads. Queries and writes are deliberately local
// so a transaction that fails midway cannot leak a partial block or approval.
export const adminFirestore = {
  collection: (name: string) => new Query(name),
  runTransaction: vi.fn(async (work: (tx: object) => Promise<unknown>, options?: { readOnly: boolean }) => {
    for (let attempt = 0; attempt < 5; attempt++) {
      const source = new Map(records);
      const read = new Set<string>();
      transactions.push(read);
      const writes = new Map<string, Data | undefined>();
      const get = (ref: Ref) => {
        read.add(ref.path);
        return snapshot(ref, source.get(ref.path));
      };
      const result = await work({
        get: (target: Ref | Query) => {
          if (!(target instanceof Query)) return get(target);
          const result = target.read(source);
          for (const doc of result.docs) read.add(doc.ref.path);
          return result;
        },
        getAll: (...refs: Ref[]) => {
          if (refs[0]?.path.startsWith("user_aggregates/")) chunks.push(refs.length);
          return refs.map(get);
        },
        create: (ref: Ref, data: Data) => {
          if (get(ref).exists || writes.has(ref.path)) throw new Error("document already exists");
          writes.set(ref.path, data);
        },
        set: (ref: Ref, data: Data, options?: { merge: boolean }) =>
          writes.set(ref.path, options?.merge ? { ...source.get(ref.path), ...data } : data),
        update: (ref: Ref, data: Data) => writes.set(ref.path, { ...source.get(ref.path), ...data }),
        delete: (ref: Ref) => writes.set(ref.path, undefined),
      });
      if (options?.readOnly && writes.size) throw new Error("write in read-only transaction");
      if ([...read].some((path) => source.get(path) !== records.get(path))) continue;
      for (const [path, data] of writes) {
        if (data) {
          const stored = { ...data };
          for (const [key, value] of Object.entries(stored)) {
            if (value instanceof FieldValue && value.isEqual(FieldValue.delete())) delete stored[key];
          }
          records.set(path, stored);
        } else records.delete(path);
      }
      return result;
    }
    throw new Error("transaction retry limit");
  }),
};
