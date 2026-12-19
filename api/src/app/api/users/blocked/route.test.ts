import { beforeEach, describe, expect, it, vi } from "vitest";
import { minuteCheck, records, request, resetSocial } from "../../friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("../../friends/social-test-helpers"));
import { GET } from "./route";

describe("GET /api/users/blocked", () => {
  beforeEach(() => resetSocial("a", "b", "c"));

  it("requires a current signed-in account", async () => {
    expect((await GET(request("users/blocked"))).status).toBe(401);
    expect((await GET(request("users/blocked", "revoked"))).status).toBe(401);
  });

  it("applies a per-account read throttle", async () => {
    minuteCheck.mockResolvedValueOnce({ ok: false, retryAfterMs: 9000 });
    const result = await GET(request("users/blocked", "a"));
    expect(result.status).toBe(429);
    expect(result.headers.get("retry-after")).toBe("9");
  });

  it("returns only caller-owned blocks without profile or reciprocal-block disclosure", async () => {
    records.set("users/a/blocked/b", { created_at: { toMillis: () => 1000 } });
    records.set("users/a/blocked/missing", {});
    records.set("users/a/blocked/demo-maya", {});
    records.set("users/b/blocked/c", {});
    records.set("users/c/blocked/a", {});
    const result = await GET(request("users/blocked?uid=b", "a"));
    expect(result.headers.get("cache-control")).toBe("private, no-store");
    expect(await result.json()).toEqual({
      blocked: [
        { user_id: "b", handle: null, blocked_at: 1000 },
        { user_id: "missing", handle: null, blocked_at: 0 },
      ],
      next_cursor: null,
    });
  });

  it("orders stable pages, keeps cursors out of URLs, and rejects malformed cursors", async () => {
    for (let i = 101; i > 0; i--) records.set("users/a/blocked/u" + String(i).padStart(3, "0"), {});
    const page = await (await GET(request("users/blocked", "a"))).json();
    expect(page.blocked).toHaveLength(100);
    expect(page.blocked[0].user_id).toBe("u001");
    const next = request("users/blocked", "a");
    next.headers.set("X-Blocked-After", page.next_cursor);
    expect(await (await GET(next)).json()).toEqual({
      blocked: [{ user_id: "u101", handle: null, blocked_at: 0 }], next_cursor: null,
    });
    next.headers.set("X-Blocked-After", "bad/id");
    expect((await GET(next)).status).toBe(400);
  });
});
