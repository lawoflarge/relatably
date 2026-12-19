import { describe, it, expect, vi, beforeEach } from "vitest";

const { adminFirestore, adminAuth } = vi.hoisted(() => ({
  adminFirestore: {
    collection: vi.fn(),
    doc: vi.fn(),
    runTransaction: vi.fn(),
  },
  adminAuth: { verifyIdToken: vi.fn(), getUser: vi.fn() },
}));
vi.mock("@/lib/firebase", () => ({ adminFirestore, adminAuth }));

import { DELETE } from "./route";
import { hashDeviceToken } from "@/lib/hash";

function setupSubmission(data: Record<string, unknown> | null, count = 5, profile: Record<string, unknown> | null = {}) {
  const accountRef = {};
  const submissionRef = {
    get: vi.fn().mockResolvedValue({ exists: data !== null, data: () => data }),
    delete: vi.fn().mockResolvedValue({}),
  };
  const clusterRef = {};
  adminFirestore.collection.mockImplementation((name: string) => {
    if (name === "users") return { doc: () => accountRef };
    if (name === "submissions") return { doc: vi.fn(() => submissionRef) };
    throw new Error(`unexpected collection ${name}`);
  });
  adminFirestore.doc.mockReturnValue(clusterRef);

  const txDelete = vi.fn();
  const txUpdate = vi.fn();
  adminFirestore.runTransaction.mockImplementation(async (cb) => {
    return cb({
      get: vi.fn().mockImplementation(async (ref: unknown) => {
        if (txDelete.mock.calls.length || txUpdate.mock.calls.length) throw new Error("read after write");
        if (ref === accountRef) return { exists: !!profile, data: () => profile };
        if (ref === submissionRef) {
          return { exists: data !== null, data: () => data };
        }
        return { data: () => ({ submission_count: count }) };
      }),
      delete: txDelete,
      update: txUpdate,
    });
  });
  return { submissionRef, clusterRef, txDelete, txUpdate };
}

const buildReq = (body: unknown = {}, token?: string) => {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (token) headers.authorization = `Bearer ${token}`;
  return new Request("http://localhost/api/submissions/sub_1", {
    method: "DELETE",
    headers,
    body: JSON.stringify(body),
  });
};

describe("DELETE /api/submissions/[id]", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("404 when submission does not exist", async () => {
    setupSubmission(null);
    const res = await DELETE(buildReq(), { params: Promise.resolve({ id: "sub_1" }) });
    expect(res.status).toBe(404);
  });

  it("does not fall back to device access when the supplied identity is invalid", async () => {
    setupSubmission({ user_id: "owner" });
    adminAuth.verifyIdToken.mockRejectedValueOnce(new Error("expired"));
    const res = await DELETE(buildReq({ device_token: "dev-token" }, "expired"), {
      params: Promise.resolve({ id: "sub_1" }),
    });
    expect(res.status).toBe(401);
    expect(adminAuth.verifyIdToken).toHaveBeenCalledWith("expired", true);
    expect(adminFirestore.runTransaction).not.toHaveBeenCalled();
  });

  it.each([{ deletion_pending: true }, null])("refuses a stale signed delete after account cleanup (%s)", async (profile) => {
    adminAuth.verifyIdToken.mockResolvedValueOnce({ uid: "u-me" });
    adminAuth.getUser.mockRejectedValueOnce({ code: "auth/user-not-found" });
    const { txDelete, txUpdate } = setupSubmission({ user_id: "u-me", normalized_cluster_id: "c1" }, 5, profile);
    const result = await DELETE(buildReq({}, "signed"), { params: Promise.resolve({ id: "sub_1" }) });
    expect(result.status).toBe(401);
    expect(txDelete).not.toHaveBeenCalled();
    expect(txUpdate).not.toHaveBeenCalled();
  });

  it("403 when caller is neither owner-by-auth nor owner-by-device", async () => {
    setupSubmission({
      user_id: "u-other",
      device_user_id: "abc",
      normalized_cluster_id: "c1",
    });
    adminAuth.verifyIdToken.mockResolvedValue({ uid: "u-me" });
    const res = await DELETE(buildReq({}, "tok"), { params: Promise.resolve({ id: "sub_1" }) });
    expect(res.status).toBe(403);
  });

  it.each([null, "other"])("denies deletion on a shared installation by a nonowner (%s)", async (uid) => {
    if (uid) adminAuth.verifyIdToken.mockResolvedValue({ uid });
    const { txDelete, txUpdate } = setupSubmission({
      user_id: "owner", device_user_id: hashDeviceToken("shared"), normalized_cluster_id: "c1",
    });
    const res = await DELETE(buildReq({ device_token: "shared" }, uid ?? undefined), {
      params: Promise.resolve({ id: "sub_1" }),
    });
    expect(res.status).toBe(403);
    expect(txDelete).not.toHaveBeenCalled();
    expect(txUpdate).not.toHaveBeenCalled();
  });

  it("keeps anonymized former account votes private", async () => {
    const { txDelete } = setupSubmission({
      user_id: null, deleted_by_user_at: new Date(), device_user_id: hashDeviceToken("shared"),
    });
    const res = await DELETE(buildReq({ device_token: "shared" }), {
      params: Promise.resolve({ id: "sub_1" }),
    });
    expect(res.status).toBe(403);
    expect(txDelete).not.toHaveBeenCalled();
  });

  it("200 + delete when owner by uid", async () => {
    const { txDelete, txUpdate } = setupSubmission({
      user_id: "u-me",
      device_user_id: "abc",
      normalized_cluster_id: "c1",
      moderation_status: "passed",
    });
    adminAuth.verifyIdToken.mockResolvedValue({ uid: "u-me" });
    const res = await DELETE(buildReq({}, "tok"), { params: Promise.resolve({ id: "sub_1" }) });
    expect(res.status).toBe(200);
    expect(txDelete).toHaveBeenCalledTimes(1);
    expect(txUpdate).toHaveBeenCalledTimes(1);
    expect(txUpdate).toHaveBeenCalledWith(expect.anything(), { submission_count: 4 });
  });

  it("removes the last answer and cluster atomically", async () => {
    const { submissionRef, clusterRef, txDelete, txUpdate } = setupSubmission({
      user_id: "u-me",
      normalized_cluster_id: "c1",
      moderation_status: "passed",
    }, 1);
    adminAuth.verifyIdToken.mockResolvedValue({ uid: "u-me" });
    const res = await DELETE(buildReq({}, "tok"), { params: Promise.resolve({ id: "sub_1" }) });
    expect(res.status).toBe(200);
    expect(submissionRef.get).not.toHaveBeenCalled();
    expect(txDelete).toHaveBeenCalledWith(submissionRef);
    expect(txDelete).toHaveBeenCalledWith(clusterRef);
    expect(txUpdate).not.toHaveBeenCalled();
  });

  it("does not decrement again when another DELETE already removed the same vote", async () => {
    const { txDelete, txUpdate } = setupSubmission(null);
    const res = await DELETE(buildReq({ device_token: "dev-token" }), {
      params: Promise.resolve({ id: "removed" }),
    });
    expect(res.status).toBe(404);
    expect(txDelete).not.toHaveBeenCalled();
    expect(txUpdate).not.toHaveBeenCalled();
    expect(adminFirestore.doc).not.toHaveBeenCalled();
  });

  it("200 + delete when owner by device_token hash", async () => {
    // hash of "dev-token" — generate inline so test is deterministic
    const crypto = await import("node:crypto");
    const hash = crypto.createHash("sha256").update("dev-token").digest("hex");
    const { txDelete } = setupSubmission({
      user_id: null,
      device_user_id: hash,
      normalized_cluster_id: "c1",
      moderation_status: "passed",
    });
    const res = await DELETE(
      buildReq({ device_token: "dev-token" }),
      { params: Promise.resolve({ id: "sub_1" }) },
    );
    expect(res.status).toBe(200);
    expect(txDelete).toHaveBeenCalledTimes(1);
  });

  it.each(["blocked", "pending"])("skips cluster decrement for an uncounted %s submission", async (status) => {
    const { txDelete, txUpdate } = setupSubmission({
      user_id: "u-me",
      device_user_id: "abc",
      normalized_cluster_id: "c1",
      moderation_status: status,
    });
    adminAuth.verifyIdToken.mockResolvedValue({ uid: "u-me" });
    const res = await DELETE(buildReq({}, "tok"), { params: Promise.resolve({ id: "sub_1" }) });
    expect(res.status).toBe(200);
    expect(txDelete).toHaveBeenCalledTimes(1);
    expect(txUpdate).not.toHaveBeenCalled();
  });
});
