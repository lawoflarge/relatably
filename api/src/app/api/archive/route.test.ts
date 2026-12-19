import { describe, it, expect, vi, beforeEach } from "vitest";
import { FieldPath, Timestamp } from "firebase-admin/firestore";

const { fakeFirestore } = vi.hoisted(() => ({ fakeFirestore: { collection: vi.fn() } }));
vi.mock("@/lib/firebase", () => ({ adminFirestore: fakeFirestore }));

import { GET } from "./route";

const seed = Timestamp.fromDate(new Date("2026-03-01T00:00:00Z"));
const time = (day: number) => Timestamp.fromDate(new Date(Date.UTC(2026, 4, day)));

function question(id: string, scheduled: Timestamp, status = "revealed", source = "curated_365") {
  return { id, data: () => ({ text: id + "?", created_at: seed, scheduled_drop_at: scheduled, status, source }) };
}

function answer(id: string, canonical_text: string, final_rank: number, submission_count = 1, final_pct_of_total = 0.1) {
  return { id, data: () => ({ canonical_text, final_rank, submission_count, final_pct_of_total }) };
}

// Run the actual requested field ordering, exclusive boundary and limit against
// in-memory Firestore timestamps. Reusing fixed per-page responses hides skipped ties.
function rounds(rows: ReturnType<typeof question>[], answers: Record<string, ReturnType<typeof answer>[]> = {}) {
  const reads: string[] = [];
  fakeFirestore.collection.mockImplementation((name: string) => {
    if (name === "answer_clusters") return {
      where: (_key: string, _op: string, id: string) => ({
        orderBy: () => ({ limit: (n: number) => ({ get: async () => ({ docs: answers[id]?.slice(0, n) ?? [] }) }) }),
      }),
    };
    if (name !== "questions") throw new Error(name);
    let status: string | undefined;
    let field: "scheduled_drop_at" | "created_at";
    let identified = false;
    let after: Timestamp | undefined;
    let afterId: string | undefined;
    let max = 0;
    return {
      where(_key: string, _op: string, value: string) { status = value; return this; },
      orderBy(key: typeof field | FieldPath, direction: string) {
        expect(direction).toBe("desc");
        if (typeof key === "string") field = key;
        else identified = key.isEqual(FieldPath.documentId());
        return this;
      },
      startAfter(at: Timestamp | typeof rows[number], id?: string) {
        after = at instanceof Timestamp ? at : at.data().scheduled_drop_at;
        afterId = at instanceof Timestamp ? id : at.id;
        return this;
      },
      limit(size: number) { max = size; return this; },
      async get() {
        const docs = rows.filter((row) => {
          if (status && row.data().status !== status) return false;
          const at = row.data()[field];
          return !after || at < after || (identified && afterId && at.isEqual(after) && row.id < afterId);
        }).sort((a, b) => {
          const ax = a.data()[field], bx = b.data()[field];
          return ax.isEqual(bx) ? b.id.localeCompare(a.id) : ax > bx ? -1 : 1;
        }).slice(0, max);
        reads.push(...docs.map((row) => row.id));
        return { docs, size: docs.length, empty: docs.length === 0 };
      },
    };
  });
  return { reads };
}

const fetchPage = async (limit = 20, cursor?: string) => {
  const params = new URLSearchParams({ limit: String(limit) });
  if (cursor) params.set("cursor", cursor);
  const response = await GET(new Request("http://localhost/api/archive?" + params));
  expect(response.status).toBe(200);
  return response.json();
};

describe("GET /api/archive", () => {
  beforeEach(() => { fakeFirestore.collection.mockReset(); });

  it("uses play dates, excludes removed answers and never promotes the runner-up", async () => {
    rounds([question("q1", time(9)), question("q2", time(8))], {
      q1: [
        answer("gone", "removed", 1, 0), answer("c1a", "yes", 1),
        answer("c1b", "no", 2), answer("c1c", "maybe", 3),
      ],
      q2: [
        answer("gone2", "retired", 1, 0), answer("demo-1", "fixture", 1),
        answer("blank", " ", 1), answer("old", "unreadable", 1, 1, -2), answer("c2a", "italy", 2),
      ],
    });
    const body = await fetchPage();
    expect(body.tiles).toEqual([
      { question_id: "q1", question_text: "q1?", verdict_text: "yes",
        top_clusters: ["yes", "no", "maybe"], created_at: "2026-05-09T00:00:00.000Z" },
      { question_id: "q2", question_text: "q2?", verdict_text: "",
        top_clusters: ["italy"], created_at: "2026-05-08T00:00:00.000Z" },
    ]);
    expect(body.next_cursor).toBeNull();
  });

  it("does not lose rows at a tied boundary or round off sub-millisecond timestamps", async () => {
    const same = new Timestamp(time(8).seconds, 900000);
    const earlier = new Timestamp(time(8).seconds, 899000);
    const rows = [
      question("d", earlier), question("a", same), question("b", same),
      question("c", time(9)), question("e", time(7)),
    ];
    rounds(rows);
    const first = await fetchPage(2);
    expect(first.next_cursor).toMatch(/^[a-zA-Z0-9_-]+$/);
    // Deleting the boundary row and inserting a newer round must not affect the tail.
    rows.splice(2, 1, question("f", time(10)));
    const second = await fetchPage(2, first.next_cursor);
    const third = await fetchPage(2, second.next_cursor);
    expect([first, second, third].flatMap((page) => page.tiles.map((t: { question_id: string }) => t.question_id)))
      .toEqual(["c", "b", "a", "d", "e"]);
    expect(third.next_cursor).toBeNull();
  });

  it("skips a whole year of pending rounds before reading and excludes live and demo records", async () => {
    const future = new Timestamp(Timestamp.now().seconds + 86400, 0);
    const { reads } = rounds([
      ...Array.from({ length: 365 }, (_, i) => question("future-" + i, future, "scheduled")),
      question("active", time(12), "live"), question("pending", time(11), "scheduled"),
      question("demo-you", time(10)), question("seeded", time(9), "revealed", "demo_reviewer"),
      question("real", time(8)),
    ]);
    const result = await fetchPage(1);
    expect(result.tiles).toMatchObject([{ question_id: "real" }]);
    expect(reads.length).toBeLessThanOrEqual(6);
    expect(reads.some((id) => id.startsWith("future-"))).toBe(false);
  });

  it("bounds scans and advances even through a page filled with hidden rounds", async () => {
    const { reads } = rounds([
      ...Array.from({ length: 36 }, (_, i) => question("hidden-" + i, time(10), "scheduled")),
      question("real", time(6)),
    ]);
    let page = await fetchPage(2);
    expect(page.tiles).toEqual([]);
    expect(reads.length).toBeLessThan(36);
    const seen = new Set<string>();
    while (page.tiles.length === 0 && page.next_cursor) {
      expect(seen.has(page.next_cursor)).toBe(false);
      seen.add(page.next_cursor);
      expect(seen.size).toBeLessThan(20);
      page = await fetchPage(2, page.next_cursor);
    }
    expect(page.tiles).toMatchObject([{ question_id: "real" }]);
    expect(page.next_cursor).toBeNull();
  });

  it("accepts legacy ISO cursors as an exclusive date boundary", async () => {
    rounds([question("a", time(8)), question("b", time(7))]);
    const page = await fetchPage(20, time(8).toDate().toISOString());
    expect(page.tiles).toMatchObject([{ question_id: "b" }]);
    expect(page.next_cursor).toBeNull();
  });

  it("rejects malformed, out-of-range and nested-path cursors before any Firestore call", async () => {
    const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    for (const cursor of ["", "not-a-date", "2026-02-31T12:00:00.000Z", "0", "x".repeat(3000),
      encode([12, 0, "nested/row"]), encode([12, 0, ""]), encode([12, 0, ".."]),
      encode([12, -1, "id"]), encode([12.1, 0, "id"]), encode([12, 1000000000, "id"]),
      encode([1e15, 0, "id"]), encode([1, 0, "id", "extra"]), encode([12, 0, {}])]) {
      const response = await GET(new Request("http://localhost/api/archive?cursor=" + encodeURIComponent(cursor)));
      expect(response.status).toBe(400);
    }
    expect(fakeFirestore.collection).not.toHaveBeenCalled();
  });

  it("returns an explicit empty page if no rounds are available", async () => {
    rounds([]);
    expect(await fetchPage()).toEqual({ tiles: [], next_cursor: null });
  });

  it("defaults to 20 tiles and clamps large page requests to 50", async () => {
    rounds(Array.from({ length: 100 }, (_, i) => question("round-" + i, time(7))));
    const res = await GET(new Request("http://localhost/api/archive"));
    expect((await res.json()).tiles).toHaveLength(20);
    expect((await fetchPage(5)).tiles).toHaveLength(5);
    expect((await fetchPage(999)).tiles).toHaveLength(50);
  });
});
