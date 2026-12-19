import { hashDeviceToken } from "@/lib/hash";
import { describe, it, expect, vi, beforeEach } from "vitest";
import {
  adminAuth, adminFirestore, deleted, deleteDocument, records, request, resetSocial,
} from "../../friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("../../friends/social-test-helpers"));
vi.mock("@/lib/moderationReview", () => ({
  reviewSubmission: async () => ({ verdict: "pass", skipped: true }),
}));
import { POST } from "./route";
import { POST as submit } from "../../submit/route";
import { POST as register } from "../../auth/me/route";

const remove = (user?: string) => POST(request("account/delete", user, undefined, "POST"));

describe("POST /api/account/delete", () => {
  beforeEach(() => resetSocial("a", "b", "revoked"));

  it("rejects unauthenticated, invalid and revoked credentials before changing data", async () => {
    for (const id of [undefined, "invalid", "revoked"]) expect((await remove(id)).status).toBe(401);
    expect(adminAuth.deleteUser).not.toHaveBeenCalled();
    expect(records.size).toBe(3);
  });

  it("removes account data and the entire owned block list, preserving anonymous counts and other accounts", async () => {
    for (let i = 0; i < 301; i++) records.set("users/a/blocked/p" + i, {});
    records.set("users/b/blocked/a", {});
    records.set("user_aggregates/a", { alltime_score: 700 });
    records.set("user_aggregates/b", { alltime_score: 11 });
    records.set("submissions/s", {
      user_id: "a", raw_text: "old answer", device_user_id: "d", ip_hash: "old", normalized_cluster_id: "cluster",
    });
    records.set("answer_clusters/cluster", { submission_count: 7 });
    records.set("submissions/other", { user_id: "b", raw_text: "other" });
    records.set("device_users/d", { linked_user_id: "a", device_token: "old" });
    records.set("device_users/other", { linked_user_id: "b" });
    records.set("content_reports/r", { reporter_user_id: "a", reporter_device_user_id: "d", status: "open" });
    records.set("friendships/f", { requester_id: "a", accepter_id: "b" });
    records.set("friendships/g", { requester_id: "c", accepter_id: "a" });
    records.set("friendships/h", { requester_id: "b", accepter_id: "c" });
    records.set("share_events/s", { user_id: "a" });
    records.set("leaderboard_entries/l", { user_id: "a" });

    const res = await remove("a");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
    expect(adminAuth.deleteUser).toHaveBeenCalledWith("a");
    expect([...records.keys()].filter((path) => path.startsWith("users/a/"))).toEqual([]);
    for (const path of [
      "users/a", "user_aggregates/a", "friendships/f", "friendships/g", "share_events/s", "leaderboard_entries/l",
    ]) expect(records.has(path)).toBe(false);
    expect(records.get("submissions/s")).toMatchObject({
      user_id: null, device_user_id: null, raw_text: "[deleted]", ip_hash: null,
      normalized_cluster_id: "cluster", deleted_by_user_at: expect.anything(),
    });
    expect(records.get("answer_clusters/cluster")).toEqual({ submission_count: 7 });
    expect(records.get("device_users/d")?.linked_user_id).toBeNull();
    expect(records.get("content_reports/r")).toMatchObject({
      reporter_user_id: null, reporter_device_user_id: null, reporter_ip_hash: null, status: "open",
    });
    expect(records.get("submissions/other")).toEqual({ user_id: "b", raw_text: "other" });
    expect(records.get("device_users/other")).toEqual({ linked_user_id: "b" });
    expect(records.has("friendships/h")).toBe(true);
    expect(records.has("users/b/blocked/a")).toBe(true);
    expect(records.has("users/b")).toBe(true);
    expect(records.get("user_aggregates/b")).toEqual({ alltime_score: 11 });
  });

  it("severs the vote binding without erasing any installation's replay protection", async () => {
    const attempts = [
      { hash: "acknowledged", binding: "old-vote" },
      { hash: "guest", binding: "guest-vote" },
      { hash: "other", binding: "other-vote" },
    ];
    records.set("submissions/original", { user_id: "a", attempt_binding: "old-vote" });
    records.set("submissions/guest", { user_id: null, attempt_binding: "guest-vote" });
    records.set("device_users/d", { linked_user_id: "b", answer_attempts: attempts });
    records.set("device_users/d2", { linked_user_id: "a", answer_attempts: attempts });
    expect((await remove("a")).status).toBe(200);
    expect(records.get("submissions/original")).not.toHaveProperty("attempt_binding");
    expect(records.get("submissions/guest")?.attempt_binding).toBe("guest-vote");
    for (const id of ["d", "d2"]) {
      const ledger = records.get("device_users/" + id)?.answer_attempts;
      expect(ledger).toEqual(attempts);
      expect(JSON.stringify(ledger)).not.toContain("original");
    }
  });

  it("cannot relink or recreate an anonymized answer via a delayed signed or guest retry", async () => {
    records.set("questions/q", { status: "live" });
    const body = {
      question_id: "q", raw_text: "italy", dwell_ms: 5000, device_token: "installation",
      submission_nonce: "0a9cb952-17ab-4004-ab14-cef76b69af07",
    };
    const device = "device_users/" + hashDeviceToken(body.device_token);
    const response = await submit(request("submit", "a", body));
    expect(response.status).toBe(200);
    const { submission_id: id } = await response.json();
    const ledger = records.get(device)?.answer_attempts;
    const binding = records.get("submissions/" + id)?.attempt_binding;
    expect(binding).toEqual(expect.any(String));
    expect(ledger).toEqual([{ hash: expect.any(String), binding }]);
    expect(JSON.stringify(ledger)).not.toContain(id);

    expect((await remove("a")).status).toBe(200);
    expect(records.get("submissions/" + id)).not.toHaveProperty("attempt_binding");
    expect(records.get(device)?.answer_attempts).toEqual(ledger);
    expect((await submit(request("submit", "a", body))).status).toBe(401);
    expect((await submit(request("submit", undefined, body))).status).toBe(409);
    expect([...records.keys()].filter((key) => key.startsWith("submissions/"))).toEqual(["submissions/" + id]);
  });

  it("leaves a private retryable marker after an auth error and does not leak provider details", async () => {
    adminAuth.deleteUser.mockRejectedValueOnce(new Error("provider details"));
    const failed = await remove("a");
    expect(failed.status).toBe(503);
    expect(await failed.json()).toEqual({ error: "account deletion incomplete" });
    expect(records.get("users/a")).toEqual({ is_public: false, deletion_pending: true });
    expect((await register(request("auth/me", "a", { is_public: true }))).status).toBe(404);
    expect((await remove("a")).status).toBe(200);
    expect(records.has("users/a")).toBe(false);
  });

  it("does not delete the identity if data cleanup fails", async () => {
    adminFirestore.runTransaction.mockRejectedValueOnce(new Error("temporary failure"));
    expect((await remove("a")).status).toBe(503);
    expect(adminAuth.deleteUser).not.toHaveBeenCalled();
    expect((await remove("a")).status).toBe(200);
  });

  it("permits interrupted marker cleanup only when the identity is already gone", async () => {
    deleteDocument.mockImplementationOnce(async (path) => { records.delete(path); })
      .mockRejectedValueOnce(new Error("temporary failure"));
    expect((await remove("a")).status).toBe(503);
    expect(deleted.has("a")).toBe(true);
    expect(records.get("users/a")?.deletion_pending).toBe(true);
    expect((await remove("a")).status).toBe(200);
    expect(records.has("users/a")).toBe(false);
    expect(adminAuth.deleteUser).toHaveBeenCalledTimes(1);
    records.set("users/revoked", { deletion_pending: true });
    expect((await remove("revoked")).status).toBe(401);
    expect(records.has("users/revoked")).toBe(true);
  });

  it("treats a concurrent provider user-not-found result as completed deletion", async () => {
    adminAuth.deleteUser.mockRejectedValueOnce({ code: "auth/user-not-found" });
    expect((await remove("a")).status).toBe(200);
    expect(records.has("users/a")).toBe(false);
  });
});
