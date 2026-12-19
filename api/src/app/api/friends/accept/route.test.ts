import { beforeEach, describe, expect, it, vi } from "vitest";
import { params, publicPlayer, records, request, resetSocial } from "../social-test-helpers";

vi.mock("@/lib/firebase", () => import("../social-test-helpers"));
import { POST } from "./route";
import { POST as invite } from "../request/route";
import { DELETE } from "../[id]/route";

const accept = (user: string | undefined, id = "legacy") =>
  POST(request("friends/accept", user, { friendship_id: id }));
const pending = { requester_id: "a", accepter_id: "b", status: "pending" };

describe("POST /api/friends/accept", () => {
  beforeEach(() => {
    resetSocial("a", "b");
    records.set("friendships/legacy", pending);
  });

  it("requires the actual recipient and conceals other people's friendships", async () => {
    expect((await accept(undefined)).status).toBe(401);
    expect((await accept("revoked")).status).toBe(401);
    for (const [user, id] of [["a", "legacy"], ["c", "legacy"], ["b", "missing"], ["b", "a/b/c"]]) {
      const res = await accept(user, id);
      expect(res.status).toBe(404);
      expect(await res.json()).toEqual({ error: "not found" });
    }
    expect(records.get("friendships/legacy")).toEqual(pending);
  });

  it("accepts a legacy request once and returns the same answer on retry", async () => {
    const expected = { id: "legacy", status: "accepted" };
    expect(await (await accept("b")).json()).toEqual(expected);
    const accepted = records.get("friendships/legacy");
    expect(accepted).toMatchObject({ status: "accepted", accepted_at: expect.anything() });
    expect(await (await accept("b")).json()).toEqual(expected);
    expect(records.get("friendships/legacy")).toBe(accepted);
  });

  it.each([
    ["users/a/blocked/b", {}],
    ["users/b/blocked/a", {}],
    ["users/a", { ...publicPlayer, is_public: false }],
    ["users/a", { ...publicPlayer, shadowbanned: true }],
    ["users/b", { ...publicPlayer, shadowbanned: true }],
  ] as const)("denies stale approvals after a block or visibility change, %s", async (path, data) => {
    records.set(path, data);
    expect((await accept("b")).status).toBe(404);
    expect(records.get("friendships/legacy")).toEqual(pending);
  });

  it("rejects orphaned requests", async () => {
    records.delete("users/a");
    expect((await accept("b")).status).toBe(404);
    expect(records.get("friendships/legacy")).toEqual(pending);
  });

  it("an old approval and a delayed removal cannot affect the next request for the pair", async () => {
    records.delete("friendships/legacy");
    const send = async () => (await (await invite(request("friends/request", "a", { target_user_id: "b" }))).json()).id;
    const first = await send();
    expect((await DELETE(request("friends", "a"), params(first))).status).toBe(200);
    const next = await send();
    expect(next).not.toEqual(first);
    for (const stale of [first, first.split("~")[0]]) {
      expect((await accept("b", stale)).status).toBe(404);
      expect((await DELETE(request("friends", "a"), params(stale))).status).toBe(404);
    }
    expect(await (await accept("b", next)).json()).toEqual({ id: next, status: "accepted" });
  });
});
