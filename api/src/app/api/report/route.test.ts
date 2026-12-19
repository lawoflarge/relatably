import { describe, it, expect, vi, beforeEach } from "vitest";

const addMock = vi.fn();
vi.mock("@/lib/firebase", () => ({
  adminFirestore: {
    collection: vi.fn(() => ({ add: addMock, doc: (id: string) => ({ id }) })),
    runTransaction: vi.fn(),
  },
  adminAuth: { verifyIdToken: vi.fn(), getUser: vi.fn() },
}));
vi.mock("firebase-admin/firestore", () => ({
  FieldValue: { serverTimestamp: () => "__ts__" },
}));

const { ipCheckMock, dailyCheckMock } = vi.hoisted(() => ({
  ipCheckMock: vi.fn(),
  dailyCheckMock: vi.fn(),
}));
vi.mock("@/lib/ratelimit", () => ({
  getRateLimiter: () => ({ check: ipCheckMock }),
  getDailyRateLimiter: () => ({ check: dailyCheckMock }),
}));

import { POST } from "./route";
import { adminAuth, adminFirestore } from "@/lib/firebase";

const buildReq = (body: unknown, token?: string) => {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (token) headers.authorization = `Bearer ${token}`;
  return new Request("http://localhost/api/report", {
    method: "POST",
    headers,
    body: JSON.stringify(body),
  });
};

describe("POST /api/report", () => {
  beforeEach(() => {
    addMock.mockReset();
    addMock.mockResolvedValue({ id: "rep_1" });
    (adminAuth.verifyIdToken as ReturnType<typeof vi.fn>).mockReset();
    ipCheckMock.mockReset();
    dailyCheckMock.mockReset();
    ipCheckMock.mockResolvedValue({ ok: true, retryAfterMs: 0 });
    dailyCheckMock.mockResolvedValue({ ok: true, retryAfterMs: 0 });
  });

  it("400 when body fails validation", async () => {
    const res = await POST(buildReq({ target_type: "wrong", target_id: "x" }));
    expect(res.status).toBe(400);
  });

  it("400 when neither auth header nor device_token is provided", async () => {
    const res = await POST(buildReq({ target_type: "cluster", target_id: "c1" }));
    expect(res.status).toBe(400);
    expect(addMock).not.toHaveBeenCalled();
  });

  it("rejects a revoked account even when a device token is supplied", async () => {
    vi.mocked(adminAuth.verifyIdToken).mockRejectedValueOnce(new Error("revoked"));
    const res = await POST(buildReq({ target_type: "user", target_id: "u", device_token: "dev-1" }, "revoked"));
    expect(adminAuth.verifyIdToken).toHaveBeenCalledWith("revoked", true);
    expect(res.status).toBe(401);
    expect(addMock).not.toHaveBeenCalled();
  });

  it("accepts anonymous reports with a device_token", async () => {
    const res = await POST(
      buildReq({ target_type: "cluster", target_id: "c1", device_token: "dev-1" }),
    );
    expect(res.status).toBe(200);
    expect(addMock).toHaveBeenCalledTimes(1);
    const doc = addMock.mock.calls[0][0];
    expect(doc.target_type).toBe("cluster");
    expect(doc.target_id).toBe("c1");
    expect(doc.reporter_user_id).toBeNull();
    expect(doc.reporter_device_user_id).toMatch(/^[a-f0-9]{64}$/);
    expect(doc.status).toBe("open");
  });

  it.each(["pending", "deleted"])("refuses a stale report after account cleanup (%s)", async (state) => {
    (adminAuth.verifyIdToken as ReturnType<typeof vi.fn>).mockResolvedValueOnce({ uid: "u-42" });
    vi.mocked(adminAuth.getUser).mockRejectedValueOnce({ code: "auth/user-not-found" });
    const get = vi.fn(() => ({ exists: state === "pending", data: () => state === "pending" ? { deletion_pending: true } : undefined }));
    (adminFirestore.runTransaction as ReturnType<typeof vi.fn>).mockImplementationOnce((fn) => fn({ get, set: addMock }));
    const res = await POST(buildReq({ target_type: "cluster", target_id: "c1", device_token: "dev-1" }, "tok"));
    expect(res.status).toBe(401);
    expect(get).toHaveBeenCalledWith({ id: "u-42" });
    expect(addMock).not.toHaveBeenCalled();
  });

  it("accepts authenticated reports and records the uid", async () => {
    (adminAuth.verifyIdToken as ReturnType<typeof vi.fn>).mockResolvedValue({ uid: "u-42" });
    (adminFirestore.runTransaction as ReturnType<typeof vi.fn>).mockImplementationOnce((fn) => fn({
      get: () => ({ exists: true, data: () => ({}) }),
      set: (_ref: unknown, data: unknown) => addMock(data),
    }));
    const res = await POST(
      buildReq({ target_type: "submission", target_id: "s1", reason: "slur" }, "tok"),
    );
    expect(res.status).toBe(200);
    const doc = addMock.mock.calls[0][0];
    expect(doc.reporter_user_id).toBe("u-42");
    expect(doc.reason).toBe("slur");
  });

  it("429 when the per-IP limiter blocks (no Firestore write)", async () => {
    (adminAuth.verifyIdToken as ReturnType<typeof vi.fn>).mockResolvedValue({ uid: "u-42" });
    ipCheckMock.mockResolvedValue({ ok: false, retryAfterMs: 30000 });
    const res = await POST(buildReq({ target_type: "cluster", target_id: "c1" }, "tok"));
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("30");
    expect(addMock).not.toHaveBeenCalled();
  });

  it("429 when the per-device daily cap is exceeded", async () => {
    dailyCheckMock.mockResolvedValue({ ok: false, retryAfterMs: 3600000 });
    const res = await POST(
      buildReq({ target_type: "cluster", target_id: "c1", device_token: "dev-1" }),
    );
    expect(res.status).toBe(429);
    expect(dailyCheckMock).toHaveBeenCalled();
    expect(addMock).not.toHaveBeenCalled();
  });
});
