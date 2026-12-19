import { beforeEach, describe, expect, it, vi } from "vitest";
import { params, records, request, resetSocial } from "../../../friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("../../../friends/social-test-helpers"));
import { DELETE, POST } from "./route";
import { POST as invite } from "../../../friends/request/route";
import { POST as accept } from "../../../friends/accept/route";

const block = (me?: string, target = "b") =>
  POST(request("users/" + target + "/block", me, undefined, "POST"), params(target));
const send = (me: string, target: string) => invite(request("friends/request", me, { target_user_id: target }));

describe("POST /api/users/[id]/block", () => {
  beforeEach(() => resetSocial("a", "b", "c"));

  it("requires a real identity and rejects invalid paths or self blocks", async () => {
    expect((await block()).status).toBe(401);
    expect((await block("a", "a")).status).toBe(400);
    expect((await block("a", "unknown/id/path")).status).toBe(404);
    expect(records.size).toBe(3);
  });

  it("removes both directions atomically, is idempotent and stops relationship recreation", async () => {
    records.set("friendships/out", { requester_id: "a", accepter_id: "b", status: "pending" });
    records.set("friendships/in", { requester_id: "b", accepter_id: "a", status: "accepted" });
    records.set("friendships/unrelated", { requester_id: "c", accepter_id: "a", status: "accepted" });
    expect((await block("a")).status).toBe(200);
    const original = records.get("users/a/blocked/b");
    expect(original).toMatchObject({ created_at: expect.anything() });
    expect(records.has("friendships/out")).toBe(false);
    expect(records.has("friendships/in")).toBe(false);
    expect(records.has("friendships/unrelated")).toBe(true);
    expect((await block("a")).status).toBe(200);
    expect(records.get("users/a/blocked/b")).toBe(original);
    expect((await send("a", "b")).status).toBe(404);
    expect((await send("b", "a")).status).toBe(404);
    expect(await (await block("a", "missing")).json()).toEqual({ ok: true });
  });

  it("only removes the caller's block and does not restore stale friendships", async () => {
    const unblock = () => DELETE(request("users/b/block", "a", undefined, "DELETE"), params("b"));
    records.set("users/a/blocked/b", {});
    records.set("users/b/blocked/a", {});
    records.set("friendships/stale", { requester_id: "a", accepter_id: "b", status: "accepted" });
    expect(await (await unblock()).json()).toEqual({ ok: true });
    expect(records.has("users/a/blocked/b")).toBe(false);
    expect(records.has("users/b/blocked/a")).toBe(true);
    expect(records.has("friendships/stale")).toBe(false);
    expect((await send("a", "b")).status).toBe(404);
    records.delete("users/b/blocked/a");
    const { id } = await (await send("a", "b")).json();
    expect((await unblock()).status).toBe(200);
    expect(records.has("friendships/" + id.split("~")[0])).toBe(true);
  });

  it("rejects account writes after deletion has begun", async () => {
    records.set("users/a", { deletion_pending: true, is_public: false });
    expect((await block("a")).status).toBe(404);
    expect(records.has("users/a/blocked/b")).toBe(false);
    expect((await block("revoked")).status).toBe(401);
  });

  it("wins against a concurrent request in either direction", async () => {
    await Promise.all([send("a", "b"), send("b", "a"), block("a")]);
    expect(records.has("users/a/blocked/b")).toBe(true);
    expect([...records.keys()].filter((path) => path.startsWith("friendships/"))).toEqual([]);
  });

  it("wins against a concurrent approval", async () => {
    const { id } = await (await send("a", "b")).json();
    const approve = () => accept(request("friends/accept", "b", { friendship_id: id }));
    await Promise.all([approve(), block("a")]);
    expect(records.has("users/a/blocked/b")).toBe(true);
    expect([...records.keys()].filter((path) => path.startsWith("friendships/"))).toEqual([]);
    expect((await approve()).status).toBe(404);
  });
});
