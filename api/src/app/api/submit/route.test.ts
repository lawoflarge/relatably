import { describe, it, expect, vi, beforeEach } from "vitest";
import { hashDeviceToken, hashIp } from "@/lib/hash";
import { FieldValue } from "firebase-admin/firestore";
import * as normalization from "@/lib/normalize";
import { POST } from "./route";

const { db, authenticate, check, review, getUser } = vi.hoisted(() => ({
  db: { collection: vi.fn(), doc: vi.fn(), runTransaction: vi.fn() },
  authenticate: vi.fn(),
  getUser: vi.fn(),
  check: vi.fn(),
  review: vi.fn(),
}));

vi.mock("@/lib/firebase", () => ({ adminFirestore: db, adminAuth: { getUser } }));
vi.mock("@/lib/auth", async (original) => ({
  ...await original<typeof import("@/lib/auth")>(), requireAuth: authenticate,
}));
vi.mock("@/lib/ratelimit", () => ({ getRateLimiter: () => ({ check }) }));
vi.mock("@/lib/perspective", () => ({ evaluateToxicity: review }));

const input = { question_id: "q1", device_token: "dev1", raw_text: "  Italy  ", dwell_ms: 5000 };
const cluster = normalization.clusterId("q1", "italy");
const device = hashDeviceToken(input.device_token);
const request = (body: unknown = input) =>
  new Request("http://localhost/api/submit", {
    method: "POST",
    headers: { "content-type": "application/json", "x-forwarded-for": "1.2.3.4" },
    body: JSON.stringify(body),
  });

type Row = Record<string, unknown>;
const tx = { get: vi.fn(), set: vi.fn(), update: vi.fn() };
const where = vi.fn();
let answer = { id: "s1" };
const fixture = {
  status: "live",
  count: 0,
  profile: {} as Row | undefined,
  deviceRecord: undefined as Row | undefined,
  deviceVotes: [] as Row[],
  userVotes: [] as Row[],
};

function votes(rows: Row[]) {
  return { docs: rows.map(({ id, ...row }, i) => ({ id: id ?? "prior-" + i, ref: "submissions/" + id, data: () => row })) };
}

describe("POST /api/submit", () => {
  beforeEach(() => {
    vi.resetAllMocks();
    answer = { id: "s1" };
    Object.assign(fixture, { profile: {}, status: "live", count: 0, deviceRecord: undefined, deviceVotes: [], userVotes: [] });
    check.mockResolvedValue({ ok: true, retryAfterMs: 0 });
    authenticate.mockResolvedValue(null);
    review.mockResolvedValue({ verdict: "pass", score: 0.12, skipped: false });

    const byQuestion = { where };
    where.mockImplementation((field, operator, value) => {
      expect(operator).toBe("==");
      if (field === "question_id" && value === "q1") return byQuestion;
      if (field === "device_user_id" && value === device) return "device-query";
      if (field === "user_id" && value === "user-X") return "user-query";
      throw new Error("unexpected query");
    });
    db.collection.mockImplementation((name: string) => {
      if (name === "submissions") return { doc: () => answer, where };
      return { doc: (id: string) => name + "/" + id };
    });
    db.doc.mockImplementation((path: string) => path);
    db.runTransaction.mockImplementation((fn) => fn(tx));
    tx.get.mockImplementation(async (ref) => {
      if (tx.set.mock.calls.length || tx.update.mock.calls.length) throw new Error("read after write");
      if (ref === "users/user-X") return { exists: !!fixture.profile, data: () => fixture.profile };
      if (ref === "questions/q1") return { exists: true, data: () => ({ status: fixture.status }) };
      if (ref === "device_users/" + device) return { exists: !!fixture.deviceRecord, data: () => fixture.deviceRecord };
      if (ref === "user_aggregates/user-X") return { exists: true, data: () => ({}) };
      if (ref === "device-query") return votes(fixture.deviceVotes.map((v) => ({ device_user_id: device, ...v })));
      if (ref === "user-query") return votes(fixture.userVotes.map((v) => ({ user_id: "user-X", ...v })));
      if (ref === "answer_clusters/" + cluster) {
        return { exists: fixture.count !== 0, data: () => ({ submission_count: fixture.count }) };
      }
      throw new Error("unexpected read");
    });
  });

  it.each([
    [{}, "invalid"],
    [{ ...input, question_id: "q/x/y" }, "invalid"],
    [{ ...input, submission_nonce: "wrong" }, "invalid"],
    [{ ...input, dwell_ms: 90 }, "dwell"],
    [{ ...input, raw_text: "kys" }, "won't fly"],
    [{ ...input, raw_text: "text me +1 (202) 555-0101" }, "won't fly"],
    [{ ...input, raw_text: "Ｐ０ＲＮ" }, "won't fly"],
    [{ ...input, raw_text: "name@example.test" }, "won't fly"],
    [{ ...input, raw_text: "..." }, "empty"],
  ])("rejects malformed, rushed or locally blocked input before review", async (body, reason) => {
    const res = await POST(request(body));
    expect(res.status).toBe(400);
    expect((await res.json()).error).toContain(reason);
    expect(review).not.toHaveBeenCalled();
    expect(db.runTransaction).not.toHaveBeenCalled();
  });

  it("also screens the text that would be published before external review", async () => {
    const normalize = vi.spyOn(normalization, "normalize").mockReturnValueOnce("kys");
    try {
      const res = await POST(request());
      expect(res.status).toBe(400);
      expect((await res.json()).error).toContain("won't fly");
      expect(review).not.toHaveBeenCalled();
      expect(db.runTransaction).not.toHaveBeenCalled();
    } finally {
      normalize.mockRestore();
    }
  });

  it("returns 401 for a supplied invalid identity instead of accepting an anonymous vote", async () => {
    const req = request();
    req.headers.set("Authorization", "Bearer expired");
    expect((await POST(req)).status).toBe(401);
    expect(authenticate).toHaveBeenCalledWith(req, true);
    expect(review).not.toHaveBeenCalled();
    expect(db.runTransaction).not.toHaveBeenCalled();
  });

  it.each(["pending", "deleted"])("discards slow moderated writes when the user is %s", async (state) => {
    authenticate.mockResolvedValue({ uid: "user-X" });
    review.mockImplementationOnce(async () => {
      fixture.profile = state === "pending" ? { deletion_pending: true } : undefined;
      getUser.mockRejectedValueOnce({ code: "auth/user-not-found" });
      return { verdict: "pass", score: 0.1, skipped: false };
    });
    const res = await POST(request());
    expect(res.status).toBe(401);
    expect(tx.get).toHaveBeenCalledWith("users/user-X");
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("rechecks the account when deletion races a staged transaction", async () => {
    authenticate.mockResolvedValue({ uid: "user-X" });
    db.runTransaction.mockImplementationOnce(async (fn) => {
      await fn(tx);
      expect(tx.set).toHaveBeenCalledWith(answer, expect.anything());
      tx.set.mockClear();
      fixture.profile = { deletion_pending: true };
      return fn(tx);
    });
    expect((await POST(request())).status).toBe(401);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
    expect(review).toHaveBeenCalledTimes(1);
  });

  it("keeps the existing rate limiter ahead of moderation and writes", async () => {
    check.mockResolvedValueOnce({ ok: false, retryAfterMs: 30_000 });
    const res = await POST(request());
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("30");
    expect(review).not.toHaveBeenCalled();
    expect(db.runTransaction).not.toHaveBeenCalled();
  });

  it("atomically creates a reviewed cluster and anonymous vote with hashed identifiers", async () => {
    const res = await POST(request());
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      cluster_id: cluster, normalized_text: "italy", submission_count: 1, submission_id: answer.id,
    });
    expect(tx.set).toHaveBeenCalledWith("answer_clusters/" + cluster, expect.objectContaining({
      question_id: "q1", canonical_text: "italy", submission_count: 1,
    }));
    expect(tx.set).toHaveBeenCalledWith(answer, expect.objectContaining({
      user_id: null, device_user_id: device, ip_hash: hashIp(request()),
      tier2_score: 0.12, tier2_reviewed_at: expect.anything(), moderation_status: "passed",
    }));
    const vote = tx.set.mock.calls.find(([key]) => key === answer)![1];
    expect(vote.submitted_at_minute_of_day).toBeGreaterThanOrEqual(0);
    expect(vote.submitted_at_minute_of_day).toBeLessThan(1440);
    expect(tx.set).toHaveBeenCalledWith(
      "device_users/" + device,
      expect.objectContaining({ device_token: FieldValue.delete() }),
      { merge: true },
    );
    const installation = tx.set.mock.calls.find(([key]) => key === "device_users/" + device)![1];
    expect(installation.vote_revision).toEqual(expect.any(String));
    expect(installation).not.toHaveProperty("created_at");
    expect(installation).not.toHaveProperty("last_submission_at");
    expect(vote.submitted_at).toEqual(FieldValue.serverTimestamp());
    expect(JSON.stringify(tx.set.mock.calls)).not.toContain(input.device_token);
    expect(JSON.stringify(tx.set.mock.calls)).not.toContain("1.2.3.4");
  });

  it("clears the previous account when a signed-out installation casts a new vote", async () => {
    fixture.deviceRecord = { linked_user_id: "prior", push_token: "preserved" };
    expect((await POST(request())).status).toBe(200);
    expect(tx.set).toHaveBeenCalledWith(
      "device_users/" + device,
      expect.objectContaining({ linked_user_id: null }),
      { merge: true },
    );
    expect(tx.set).toHaveBeenCalledWith(answer, expect.objectContaining({ user_id: null }));
  });

  it.each([null, "user-X"])("keeps a replayed guest vote anonymous for caller %s", async (uid) => {
    if (uid) authenticate.mockResolvedValue({ uid });
    fixture.deviceRecord = { linked_user_id: "prior" };
    fixture.deviceVotes = [{ id: "guest", user_id: null, normalized_cluster_id: cluster, attempt_binding: "guest-only" }];
    fixture.count = 2;
    const retry = { ...input, submission_nonce: "0a9cb952-17ab-4004-ab14-cef76b69af07" };
    expect((await POST(request(retry))).status).toBe(200);
    expect(tx.set).toHaveBeenCalledExactlyOnceWith(
      "device_users/" + device,
      expect.objectContaining({ linked_user_id: null, answer_attempts: [{ hash: expect.any(String), binding: "guest-only" }] }),
      { merge: true },
    );
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("also clears a stale link on a legacy guest replay without a nonce", async () => {
    fixture.deviceRecord = { linked_user_id: "prior" };
    fixture.deviceVotes = [{ id: "guest", user_id: null, normalized_cluster_id: cluster }];
    fixture.count = 1;
    expect((await POST(request())).status).toBe(200);
    expect(tx.update).toHaveBeenCalledExactlyOnceWith("device_users/" + device, { linked_user_id: null });
    expect(tx.set).not.toHaveBeenCalled();
  });

  it("retains other votes, links the verified user and skips legacy blocked rows", async () => {
    fixture.count = 137;
    fixture.deviceVotes = [{ moderation_status: "blocked", normalized_cluster_id: cluster }];
    authenticate.mockResolvedValue({ uid: "user-X" });
    const res = await POST(request());
    expect((await res.json()).submission_count).toBe(138);
    expect(tx.update).toHaveBeenCalledWith("answer_clusters/" + cluster, { submission_count: 138 });
    expect(tx.set).toHaveBeenCalledWith(answer, expect.objectContaining({ user_id: "user-X" }));
    const installation = tx.set.mock.calls.find(([key]) => key === "device_users/" + device)![1];
    const account = tx.set.mock.calls.find(([key]) => key === "user_aggregates/user-X")![1];
    expect(installation.vote_revision).not.toEqual(account.vote_revision);
    expect(installation).not.toHaveProperty("created_at");
    expect(installation).not.toHaveProperty("last_submission_at");
    expect(tx.set).toHaveBeenCalledWith(
      "device_users/" + device, expect.objectContaining({ linked_user_id: "user-X" }), { merge: true },
    );
  });

  it("records no tier-2 score when the service is explicitly unconfigured", async () => {
    review.mockResolvedValueOnce({ verdict: "pass", skipped: true, score: 0 });
    expect((await POST(request())).status).toBe(200);
    const vote = tx.set.mock.calls.find(([key]) => key === answer)![1];
    expect(vote).not.toHaveProperty("tier2_score");
    expect(vote).not.toHaveProperty("tier2_reviewed_at");
  });

  it("never exposes a blocked answer, even while moderation is pending", async () => {
    review.mockImplementationOnce(async () => {
      expect(db.runTransaction).not.toHaveBeenCalled();
      return { verdict: "block", score: 0.93, skipped: false };
    });
    fixture.count = 5;
    const res = await POST(request());
    expect(res.status).toBe(400);
    expect(await res.json()).not.toHaveProperty("cluster_id");
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("returns a retryable failure without publishing when a configured review fails", async () => {
    review.mockRejectedValueOnce(new Error("network unavailable"));
    const res = await POST(request());
    expect(res.status).toBe(503);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("checks the live question in the committing transaction after review", async () => {
    fixture.status = "revealed";
    expect((await POST(request())).status).toBe(409);
    expect(tx.get).toHaveBeenCalledWith("questions/q1");
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it.each(["deviceVotes", "userVotes"] as const)("replays %s without counting an answer twice", async (key) => {
    if (key === "userVotes") authenticate.mockResolvedValue({ uid: "user-X" });
    fixture.count = 7;
    fixture[key] = [{ normalized_cluster_id: cluster, moderation_status: "passed" }];
    const res = await POST(request());
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ submission_count: 7, submission_id: "prior-0" });
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it.each([null, "user-X"])("denies a shared-device replay to a nonowner (%s)", async (uid) => {
    if (uid) authenticate.mockResolvedValue({ uid });
    fixture.count = 3;
    fixture.deviceVotes = [{ id: "private", user_id: "owner", normalized_cluster_id: cluster }];
    const response = await POST(request({ ...input, submission_nonce: "0a9cb952-17ab-4004-ab14-cef76b69af07" }));
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ error: "already answered" });
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("replays a shared-device vote for the authenticated owner", async () => {
    authenticate.mockResolvedValue({ uid: "user-X" });
    fixture.count = 3;
    fixture.deviceVotes = [{ id: "mine", user_id: "user-X", normalized_cluster_id: cluster }];
    const response = await POST(request());
    expect(response.status).toBe(200);
    expect((await response.json()).submission_id).toBe("mine");
    expect(tx.set).not.toHaveBeenCalled();
  });

  it.each([null, "other"])("prefers an account replay over a shared device vote (%s)", async (uid) => {
    authenticate.mockResolvedValue({ uid: "user-X" });
    fixture.count = 4;
    fixture.userVotes = [{ id: "mine", normalized_cluster_id: cluster, attempt_binding: "bound" }];
    fixture.deviceVotes = [{ id: "theirs", user_id: uid, normalized_cluster_id: cluster }];
    const res = await POST(request({ ...input, submission_nonce: "0a9cb952-17ab-4004-ab14-cef76b69af07" }));
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ submission_id: "mine", submission_count: 4 });
    expect(tx.set).toHaveBeenCalledTimes(1);
    expect(tx.set).toHaveBeenCalledWith(
      "device_users/" + device,
      expect.objectContaining({ linked_user_id: null, answer_attempts: [{ hash: expect.any(String), binding: "bound" }] }),
      { merge: true },
    );
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("rejects a second account answer even when it matches an anonymous vote here", async () => {
    authenticate.mockResolvedValue({ uid: "user-X" });
    fixture.count = 4;
    fixture.userVotes = [{ id: "mine", normalized_cluster_id: "elsewhere" }];
    fixture.deviceVotes = [{ id: "guest", user_id: null, normalized_cluster_id: cluster }];
    const res = await POST(request());
    expect(res.status).toBe(409);
    expect(await res.json()).toEqual({ error: "already answered" });
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("replays an active nonce, rejects it after deletion, then permits a fresh answer", async () => {
    const first = { ...input, submission_nonce: "1AA74A21-3B4D-44C7-BAB7-22F80B2437A8" };
    const next = { ...input, submission_nonce: "384b0969-383c-48af-a5c9-37069c88066a" };
    expect((await POST(request(first))).status).toBe(200);
    fixture.deviceRecord = tx.set.mock.calls.find(([key]) => key === "device_users/" + device)![1];
    const submitted = tx.set.mock.calls.find(([key]) => key === answer)![1];
    expect(fixture.deviceRecord).toMatchObject({
      answer_attempts: [{ hash: expect.stringMatching(/^[a-f0-9]{64}$/), binding: submitted.attempt_binding }],
    });
    expect(submitted.attempt_binding).toEqual(expect.any(String));
    expect(submitted.attempt_binding).not.toBe(answer.id);
    expect(JSON.stringify(fixture.deviceRecord)).not.toContain("submission_id");
    fixture.deviceVotes = [{ id: answer.id, ...submitted }];
    fixture.count = 1;
    tx.set.mockClear();

    const replay = await POST(request({ ...first, submission_nonce: first.submission_nonce.toLowerCase() }));
    expect(replay.status).toBe(200);
    expect((await replay.json()).submission_id).toBe("s1");
    fixture.deviceVotes = [];
    fixture.count = 0;
    expect((await POST(request(first))).status).toBe(409);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();

    answer = { id: "s2" };
    expect((await POST(request(next))).status).toBe(200);
    const record = tx.set.mock.calls.find(([key]) => key === "device_users/" + device)![1];
    expect(record.answer_attempts).toHaveLength(2);
    fixture.deviceRecord = record;
    fixture.deviceVotes = [{ id: answer.id, ...tx.set.mock.calls.find(([key]) => key === answer)![1] }];
    fixture.count = 1;
    tx.set.mockClear();
    expect((await POST(request(first))).status).toBe(409);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it.each(["deviceVotes", "userVotes"] as const)("remembers a second acknowledged nonce for %s", async (key) => {
    if (key === "userVotes") authenticate.mockResolvedValue({ uid: "user-X" });
    // A succeeded, then B (possibly another signed-in device) submitted the same answer.
    fixture.count = 5;
    fixture[key] = [{ id: "A", normalized_cluster_id: cluster, moderation_status: "passed" }];
    const retry = { ...input, submission_nonce: "0a9cb952-17ab-4004-ab14-cef76b69af07" };
    const accepted = await POST(request(retry));
    expect((await accepted.json()).submission_id).toBe("A");
    expect(tx.update).toHaveBeenCalledWith("submissions/A", { attempt_binding: expect.any(String) });
    const binding = tx.update.mock.calls[0][1].attempt_binding;
    fixture[key][0].attempt_binding = binding;
    tx.update.mockClear();
    fixture.deviceRecord = tx.set.mock.calls.find(([ref]) => ref === "device_users/" + device)![1];
    expect(fixture.deviceRecord).toMatchObject({
      answer_attempts: [{ hash: expect.any(String), binding }],
    });
    tx.set.mockClear();
    expect((await POST(request(retry))).status).toBe(200);
    fixture[key] = [];
    expect((await POST(request(retry))).status).toBe(409);
    fixture[key] = [{ id: "replacement", normalized_cluster_id: cluster }];
    expect((await POST(request(retry))).status).toBe(409);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("serializes first votes from two signed-in devices on the same account", async () => {
    authenticate.mockResolvedValue({ uid: "user-X" });
    db.runTransaction.mockImplementationOnce(async (fn) => {
      await fn(tx);
      expect(tx.get).toHaveBeenCalledWith("user_aggregates/user-X");
      expect(tx.set).toHaveBeenCalledWith(
        "user_aggregates/user-X", { vote_revision: expect.any(String) }, { merge: true },
      );
      // Another device committed first. Firestore discards the writes and retries.
      tx.set.mockClear();
      fixture.count = 1;
      fixture.userVotes = [{ id: "other", normalized_cluster_id: cluster }];
      return fn(tx);
    });
    const res = await POST(request());
    expect(await res.json()).toMatchObject({ submission_count: 1, submission_id: "other" });
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
    expect(review).toHaveBeenCalledTimes(1);
  });

  it("discards old nonce history on a new question and preserves a legacy installation", async () => {
    fixture.deviceRecord = { answer_question_id: "old", answer_attempts: ["expired"] };
    expect((await POST(request())).status).toBe(200);
    expect(tx.set).toHaveBeenCalledWith(
      "device_users/" + device,
      expect.objectContaining({ answer_question_id: "q1", answer_attempts: [] }),
      { merge: true },
    );
  });

  it("uses only the committed transaction on a racing device retry and moderates once", async () => {
    db.runTransaction.mockImplementationOnce(async (fn) => {
      // The discarded pass staged a first vote. Another process won the lock.
      await fn(tx);
      expect(tx.set).toHaveBeenCalledWith(answer, expect.anything());
      tx.set.mockClear();
      fixture.count = 8;
      fixture.deviceVotes = [{ normalized_cluster_id: cluster, moderation_status: "passed" }];
      return fn(tx);
    });
    const res = await POST(request());
    expect(await res.json()).toMatchObject({ submission_count: 8, submission_id: "prior-0" });
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
    expect(review).toHaveBeenCalledTimes(1);
  });

  it("preserves an inconsistent cluster for manual review instead of resetting its count", async () => {
    fixture.count = -1;
    expect((await POST(request())).status).toBe(503);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });

  it("declines a second answer while a previous vote is active", async () => {
    fixture.deviceVotes = [{ normalized_cluster_id: "elsewhere" }];
    expect((await POST(request())).status).toBe(409);
    expect(tx.set).not.toHaveBeenCalled();
    expect(tx.update).not.toHaveBeenCalled();
  });
});
