import { describe, it, expect, vi, beforeEach } from "vitest";

vi.mock("@/lib/firebase", () => ({
  adminFirestore: {
    collection: vi.fn(),
    runTransaction: vi.fn(),
  },
  adminAuth: { verifyIdToken: vi.fn(), getUser: vi.fn() },
}));

const { ipCheckMock } = vi.hoisted(() => ({ ipCheckMock: vi.fn() }));
vi.mock("@/lib/ratelimit", () => ({
  getRateLimiter: () => ({ check: ipCheckMock }),
}));

import { POST } from "./route";
import { adminFirestore, adminAuth } from "@/lib/firebase";

const buildRequest = (body: unknown, auth?: string) =>
  new Request("http://localhost/api/share/track", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-forwarded-for": "1.2.3.4",
      ...(auth ? { authorization: `Bearer ${auth}` } : {}),
    },
    body: JSON.stringify(body),
  });

describe("POST /api/share/track", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    process.env.BRANCH_REFERRAL_SECRET = "test-secret-32-chars-long-enough";
    ipCheckMock.mockResolvedValue({ ok: true, retryAfterMs: 0 });
  });

  it("rejects malformed body", async () => {
    const res = await POST(buildRequest({}));
    expect(res.status).toBe(400);
  });

  it("rejects unsupported banner_type", async () => {
    const res = await POST(
      buildRequest({ banner_type: "billboard", question_id: "q1", share_target: "ig_story" }),
    );
    expect(res.status).toBe(400);
  });

  it("rejects a revoked account before persisting a share", async () => {
    vi.mocked(adminAuth.verifyIdToken).mockRejectedValueOnce(new Error("revoked"));
    const res = await POST(
      buildRequest({ banner_type: "todays_take", question_id: "q1", share_target: "ig_story" }, "revoked"),
    );
    expect(adminAuth.verifyIdToken).toHaveBeenCalledWith("revoked", true);
    expect(res.status).toBe(401);
    expect(adminFirestore.collection).not.toHaveBeenCalled();
  });

  it("anonymous: writes share_event with user_id null + returns referral_code", async () => {
    const setMock = vi.fn().mockResolvedValue({});
    (adminFirestore.collection as ReturnType<typeof vi.fn>).mockReturnValue({
      doc: vi.fn(() => ({ id: "share-1", set: setMock })),
    });

    const res = await POST(
      buildRequest({ banner_type: "todays_take", question_id: "q1", share_target: "ig_story" }),
    );
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(typeof body.referral_code).toBe("string");
    expect(body.referral_code.length).toBeGreaterThan(0);

    expect(setMock).toHaveBeenCalledWith(
      expect.objectContaining({
        user_id: null,
        question_id: "q1",
        banner_type: "todays_take",
        share_target: "ig_story",
        referral_code: body.referral_code,
      }),
    );
  });

  it.each(["pending", "deleted"])("rejects a share authenticated before account cleanup (%s)", async (state) => {
    (adminAuth.verifyIdToken as ReturnType<typeof vi.fn>).mockResolvedValueOnce({ uid: "u-99" });
    vi.mocked(adminAuth.getUser).mockRejectedValueOnce({ code: "auth/user-not-found" });
    const set = vi.fn();
    const get = vi.fn(() => ({ exists: state === "pending", data: () => state === "pending" ? { deletion_pending: true } : undefined }));
    (adminFirestore.collection as ReturnType<typeof vi.fn>).mockReturnValue({ doc: (id: string) => ({ id, set }) });
    (adminFirestore.runTransaction as ReturnType<typeof vi.fn>).mockImplementationOnce((fn) => fn({ get, set }));
    const res = await POST(buildRequest({ banner_type: "verdict", question_id: "q", share_target: "system" }, "token"));
    expect(res.status).toBe(401);
    expect(get).toHaveBeenCalledWith(expect.objectContaining({ id: "u-99" }));
    expect(set).not.toHaveBeenCalled();
  });

  it("authed: writes share_event with user_id from token", async () => {
    (adminAuth.verifyIdToken as ReturnType<typeof vi.fn>).mockResolvedValue({ uid: "u-99" });
    const setMock = vi.fn().mockResolvedValue({});
    (adminFirestore.collection as ReturnType<typeof vi.fn>).mockReturnValue({
      doc: vi.fn(() => ({ id: "share-2", set: setMock })),
    });

    (adminFirestore.runTransaction as ReturnType<typeof vi.fn>).mockImplementationOnce((fn) => fn({
      get: () => ({ exists: true, data: () => ({}) }),
      set: (_ref: unknown, data: unknown) => setMock(data),
    }));
    await POST(
      buildRequest(
        { banner_type: "verdict", question_id: "q2", share_target: "tiktok" },
        "good-token",
      ),
    );
    expect(setMock).toHaveBeenCalledWith(
      expect.objectContaining({ user_id: "u-99", banner_type: "verdict" }),
    );
  });

  it("never persists raw IP — only ip_hash sha256 hex", async () => {
    const setMock = vi.fn().mockResolvedValue({});
    (adminFirestore.collection as ReturnType<typeof vi.fn>).mockReturnValue({
      doc: vi.fn(() => ({ id: "share-3", set: setMock })),
    });

    await POST(
      buildRequest({ banner_type: "called_it", question_id: "q3", share_target: "imessage" }),
    );
    const writtenDoc = setMock.mock.calls[0][0];
    expect(writtenDoc.ip_hash).toMatch(/^[a-f0-9]{64}$/);
    expect(writtenDoc.ip_hash).not.toBe("1.2.3.4");
  });

  it("429 when the per-IP limiter blocks (no share_event write)", async () => {
    ipCheckMock.mockResolvedValue({ ok: false, retryAfterMs: 30000 });
    const setMock = vi.fn().mockResolvedValue({});
    (adminFirestore.collection as ReturnType<typeof vi.fn>).mockReturnValue({
      doc: vi.fn(() => ({ id: "share-x", set: setMock })),
    });

    const res = await POST(
      buildRequest({ banner_type: "todays_take", question_id: "q1", share_target: "ig_story" }),
    );
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("30");
    expect(setMock).not.toHaveBeenCalled();
  });
});
