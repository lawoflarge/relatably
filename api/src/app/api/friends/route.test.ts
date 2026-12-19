import { beforeEach, describe, expect, it, vi } from "vitest";
import { minuteCheck, publicPlayer, records, request, resetSocial, transactions } from "./social-test-helpers";

vi.mock("@/lib/firebase", () => import("./social-test-helpers"));
import { GET } from "./route";
import { POST as invite } from "./request/route";

describe("GET /api/friends", () => {
  beforeEach(() => resetSocial("a", "b", "c"));

  it("requires authentication and returns a private, uncached empty list", async () => {
    expect((await GET(request("friends"))).status).toBe(401);
    expect((await GET(request("friends", "invalid"))).status).toBe(401);
    expect((await GET(request("friends", "revoked"))).status).toBe(401);
    const result = await GET(request("friends", "a"));
    expect(result.headers.get("cache-control")).toBe("private, no-store");
    expect(result.headers.get("vary")).toBe("Authorization");
    expect(await result.json()).toEqual({ friendships: [], next_cursor: null });
  });

  it("paginates both directions, even when the first page is filtered empty", async () => {
    for (let i = 0; i <= 100; i++) {
      const suffix = String(i).padStart(3, "0");
      records.set("friendships/out-" + suffix, {
        requester_id: "a", accepter_id: i === 100 ? "b" : "missing" + i, status: "accepted",
      });
      records.set("friendships/in-" + suffix, {
        requester_id: i === 100 ? "c" : "absent" + i, accepter_id: "a", status: "pending",
      });
    }
    const first = await (await GET(request("friends", "a"))).json();
    expect(first.friendships).toEqual([]);
    expect(first.next_cursor).toMatch(/^[a-zA-Z0-9_-]+$/);
    expect(transactions[0].has("users/b")).toBe(false);
    expect(transactions[0].has("users/c")).toBe(false);
    const next = request("friends", "a");
    next.headers.set("X-Friends-After", first.next_cursor);
    const second = await (await GET(next)).json();
    expect(second.friendships.map((f: { id: string }) => f.id)).toEqual(["out-100", "in-100"]);
    expect(second.next_cursor).toBeNull();
  });

  it("rejects malformed cursors and throttled reads before a query", async () => {
    const req = request("friends", "a");
    req.headers.set("X-Friends-After", "bad/cursor");
    expect((await GET(req)).status).toBe(400);
    minuteCheck.mockResolvedValueOnce({ ok: false, retryAfterMs: 4000 });
    const res = await GET(request("friends", "a"));
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("4");
    expect(transactions).toHaveLength(0);
  });

  it("reports authenticated directions and IDs consistently, with only approved profile fields", async () => {
    records.set("users/b", { ...publicPlayer, handle: "bob", private_note: "never return" });
    records.set("friendships/old", { requester_id: "c", accepter_id: "a", status: "accepted" });
    const invited = await invite(request("friends/request", "a", { target_user_id: "b" }));
    const { id } = await invited.json();
    const outgoing = await (await GET(request("friends", "a"))).json();
    expect(outgoing.friendships).toEqual([
      { id, status: "pending", direction: "outgoing", friend_user_id: "b", locale: "en", handle: "bob" },
      { id: "old", status: "accepted", direction: "incoming", friend_user_id: "c", locale: "en", handle: "c" },
    ]);
    const incoming = await (await GET(request("friends", "b"))).json();
    expect(incoming.friendships).toEqual([
      { id, status: "pending", direction: "incoming", friend_user_id: "a", locale: "en", handle: "a" },
    ]);
  });

  it("excludes blocked, hidden, deleted and seeded players in either direction", async () => {
    records.set("users/private", { ...publicPlayer, is_public: false });
    records.set("users/banned", { ...publicPlayer, shadowbanned: true });
    records.set("users/demo-maya", publicPlayer);
    records.set("users/a/blocked/b", {});
    records.set("users/c/blocked/a", {});
    for (const id of ["b", "c", "private", "banned", "missing", "demo-maya"]) {
      records.set("friendships/" + id, { requester_id: "a", accepter_id: id, status: "accepted" });
    }
    for (const viewer of ["a", "b", "c", "private", "banned", "missing"]) {
      expect(await (await GET(request("friends", viewer))).json()).toEqual({ friendships: [], next_cursor: null });
    }
  });
});
