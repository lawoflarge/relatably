import { describe, it, expect, vi, beforeEach } from "vitest";
import { dailyCheck, minuteCheck, publicPlayer, records, request, resetSocial, transactions } from "../../friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("../../friends/social-test-helpers"));
import { GET, POST } from "./route";

const read = (user = "a") => GET(request("auth/me", user));
const save = (user: string, body?: unknown) => POST(request("auth/me", user, body, "POST"));

describe("/api/auth/me", () => {
  beforeEach(() => resetSocial());

  it("verifies revoked credentials and returns only the caller's private state on an empty read", async () => {
    expect((await GET(request("auth/me"))).status).toBe(401);
    expect((await read("invalid")).status).toBe(401);
    expect((await save("revoked", { is_public: true })).status).toBe(401);
    const res = await read();
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    expect(await res.json()).toEqual({ uid: "a", handle: null, is_public: false, locale: "en", shadowbanned: false });
    expect(records.size).toBe(0);
  });

  it("throttles reads and refuses over-budget registration before writing a profile", async () => {
    minuteCheck.mockResolvedValueOnce({ ok: false, retryAfterMs: 2000 });
    expect((await read()).status).toBe(429);
    dailyCheck.mockResolvedValueOnce({ ok: false, retryAfterMs: 5000 });
    const response = await save("a", { is_public: true });
    expect(response.status).toBe(429);
    expect(response.headers.get("retry-after")).toBe("5");
    expect(transactions).toHaveLength(0);
    expect(records.size).toBe(0);
  });

  it("accepts a legacy bodyless POST privately and retains the actual locale", async () => {
    const req = request("auth/me", "a", undefined, "POST");
    req.headers.set("accept-language", "de-DE, en;q=0.8");
    expect(await (await POST(req)).json()).toEqual({
      uid: "a", handle: null, is_public: false, locale: "de-DE", shadowbanned: false,
    });
    expect(records.get("users/a")?.is_public).toBe(false);
  });

  it("keeps a legacy automatic public flag private until explicit consent and revokes it on opt-out", async () => {
    const legacy = { is_public: true, handle: null, locale: "en", shadowbanned: false };
    records.set("users/a", legacy);
    expect(await (await read()).json()).toEqual({ uid: "a", ...legacy, is_public: false });
    expect((await (await save("a")).json()).is_public).toBe(false);
    expect(records.get("users/a")).toBe(legacy);
    const optedIn = await (await save("a", { is_public: true })).json();
    expect(optedIn.is_public).toBe(true);
    expect(optedIn.handle).toMatch(/^Player [A-F0-9]{6}$/);
    expect(await (await read()).json()).toEqual(optedIn);
    expect(records.get("users/a")?.public_profile_version).toBe(1);
    expect((await (await save("a", { is_public: false })).json()).is_public).toBe(false);
    expect(records.get("users/a")?.public_profile_version).toBeNull();
    expect((await (await save("a", { is_public: true, public_profile_version: 1 }))).status).toBe(400);
  });

  it("preserves explicit visibility unless changed, exposing no internal fields", async () => {
    const data = { ...publicPlayer, private_note: "never return" };
    records.set("users/a", data);
    const expected = { uid: "a", handle: "player", locale: "en", shadowbanned: false, is_public: true };
    expect(await (await save("a")).json()).toEqual(expected);
    expect(records.get("users/a")).toBe(data);
    expect(await (await save("a", { is_public: false })).json()).toEqual({
      ...expected, is_public: false,
    });
    expect((await (await read()).json()).is_public).toBe(false);
    expect((await (await save("a", { is_public: true })).json()).is_public).toBe(true);
    expect(records.get("users/a")).toEqual(data);
  });

  it("refuses client attempts to set other fields, malformed JSON and invalid opt-ins", async () => {
    for (const body of [{ is_public: "true" }, { shadowbanned: false }, { is_public: true, uid: "b" }]) {
      expect((await save("a", body)).status).toBe(400);
    }
    const req = new Request("http://localhost/api/auth/me", {
      headers: { authorization: "Bearer a" }, method: "POST", body: "{",
    });
    expect((await POST(req)).status).toBe(400);
    expect(records.size).toBe(0);
  });

  it("does not reactivate or disclose disabled, deleted or deleting profiles", async () => {
    for (const flags of [{ deletion_pending: true }, { deleted_at: 1 }, { disabled: true }]) {
      const row = { ...publicPlayer, ...flags };
      records.set("users/a", row);
      expect((await read()).status).toBe(404);
      expect((await save("a", { is_public: true })).status).toBe(404);
      expect(records.get("users/a")).toBe(row);
    }
  });
});
