import { beforeEach, describe, expect, it, vi } from "vitest";
import { publicPlayer, records, request, resetSocial, transactions } from "../social-test-helpers";

vi.mock("@/lib/firebase", () => import("../social-test-helpers"));
import { POST } from "./route";

const send = (me: string | undefined, target = "b") =>
  POST(request("friends/request", me, { target_user_id: target }));

describe("POST /api/friends/request", () => {
  beforeEach(() => resetSocial("a", "b"));

  it("requires a valid identity and rejects malformed targets", async () => {
    expect((await send(undefined)).status).toBe(401);
    expect((await send("invalid")).status).toBe(401);
    expect((await send("revoked")).status).toBe(401);
    expect((await send("a", "a")).status).toBe(400);
    expect((await send("a", "")).status).toBe(400);
    expect((await send("a", "b/blocked/c")).status).toBe(404);
    expect(transactions).toHaveLength(0);
  });

  it.each([
    ["users/b", { is_public: true, shadowbanned: false }],
    ["users/a", { is_public: true, shadowbanned: false }],
    ["users/b", { ...publicPlayer, public_profile_version: 2 }],
    ["users/b", { ...publicPlayer, is_public: false }],
    ["users/b", { ...publicPlayer, disabled: true }],
    ["users/b", { ...publicPlayer, shadowbanned: true }],
    ["users/b", { ...publicPlayer, deleted_at: 1 }],
    ["users/a", { ...publicPlayer, is_public: false }],
    ["users/a", { ...publicPlayer, shadowbanned: true }],
    ["users/a/blocked/b", {}],
    ["users/b/blocked/a", {}],
  ] as const)("returns the same response for unavailable players as missing ones, %s", async (path, data) => {
    records.set(path, data);
    for (const id of ["b", "missing", "demo-maya"]) {
      const result = await send("a", id);
      expect(result.status).toBe(404);
      expect(await result.json()).toEqual({ error: "not found" });
    }
    expect([...records.keys()].filter((p) => p.startsWith("friendships/"))).toEqual([]);
  });

  it("creates one pending friendship for simultaneous opposite requests and replays", async () => {
    const [a, b] = await Promise.all([send("a"), send("b", "a")]);
    const created = await a.json();
    expect(created).toEqual({ status: "pending", id: expect.stringMatching(/^[a-f0-9]{40}~[a-f0-9]{32}$/) });
    expect(await b.json()).toEqual(created);
    expect(transactions.length).toBeGreaterThan(2);
    expect(await (await send("a")).json()).toEqual(created);
    const docs = [...records].filter(([p]) => p.startsWith("friendships/"));
    expect(docs).toHaveLength(1);
    expect(docs[0][1].status).toBe("pending");
    expect([...transactions[0]]).toEqual(expect.arrayContaining([
      "users/a", "users/b", "users/a/blocked/b", "users/b/blocked/a", docs[0][0],
    ]));
  });

  it("preserves historical IDs with either direction and never auto-accepts", async () => {
    records.set("friendships/old", { requester_id: "b", accepter_id: "a", status: "pending" });
    expect(await (await send("a")).json()).toEqual({ id: "old", status: "pending" });
    expect(records.size).toBe(3);
    records.set("users/b/blocked/a", {});
    expect((await send("a")).status).toBe(404);
  });
});
