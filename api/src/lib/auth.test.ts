import { describe, it, expect, vi, beforeEach } from "vitest";

import { adminAuth, deleted, publicPlayer, records, resetSocial } from "@/app/api/friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("@/app/api/friends/social-test-helpers"));
import { requireAuth, getOrCreateUserDoc } from "./auth";

describe("requireAuth", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("returns null when no Authorization header", async () => {
    const req = new Request("http://localhost");
    expect(await requireAuth(req)).toBeNull();
    expect(adminAuth.verifyIdToken).not.toHaveBeenCalled();
  });

  it("returns null when header is malformed (no Bearer)", async () => {
    const req = new Request("http://localhost", {
      headers: { authorization: "token-without-bearer" },
    });
    expect(await requireAuth(req)).toBeNull();
    expect(adminAuth.verifyIdToken).not.toHaveBeenCalled();
  });

  it("returns null when verifyIdToken throws", async () => {
    adminAuth.verifyIdToken.mockRejectedValueOnce(new Error("expired"));
    const req = new Request("http://localhost", {
      headers: { authorization: "Bearer bad-token" },
    });
    expect(await requireAuth(req)).toBeNull();
  });

  it("returns the decoded token on valid Bearer", async () => {
    adminAuth.verifyIdToken.mockResolvedValueOnce({ uid: "user-1" });
    const req = new Request("http://localhost", {
      headers: { authorization: "Bearer good-token" },
    });
    const decoded = await requireAuth(req);
    expect(decoded).toEqual({ uid: "user-1" });
  });
});

describe("getOrCreateUserDoc", () => {
  beforeEach(() => resetSocial());

  it("creates private defaults for a legacy request", async () => {
    const profile = await getOrCreateUserDoc("a", "en-US");
    expect(profile).toEqual({ uid: "a", handle: null, is_public: false, locale: "en-US", shadowbanned: false });
    expect(records.get("users/a")).toMatchObject({ is_public: false, created_at: expect.anything() });
  });

  it("serializes first sign-in and explicit opt-in without overwriting existing fields", async () => {
    await Promise.all([getOrCreateUserDoc("a", "de", true), getOrCreateUserDoc("a", "en")]);
    expect(records.get("users/a")).toMatchObject({ is_public: true, public_profile_version: 1 });
    const data = { ...publicPlayer, handle: "player", shadowbanned: true, locale: "en-US", other: 42 };
    records.set("users/a", data);
    await getOrCreateUserDoc("a", "en", false);
    expect(records.get("users/a")).toEqual({ ...data, is_public: false, public_profile_version: null });
  });

  it("never recreates a removed identity even if a token was verified earlier", async () => {
    deleted.add("a");
    expect(await getOrCreateUserDoc("a", "en", true)).toBeNull();
    expect(records.has("users/a")).toBe(false);
  });
});
