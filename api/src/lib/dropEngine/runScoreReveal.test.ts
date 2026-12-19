import { describe, it, expect, beforeAll, beforeEach, afterAll, vi } from "vitest";
import { initializeApp, deleteApp, type App } from "firebase-admin/app";
import { getFirestore, Timestamp, type Firestore } from "firebase-admin/firestore";
import { runScoreReveal } from "./runScoreReveal";

import { adminFirestore, deleted, records, resetSocial } from "@/app/api/friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("@/app/api/friends/social-test-helpers"));

describe("transactional score reveal", () => {
  const store = adminFirestore as unknown as Firestore;
  const submitted = Timestamp.fromMillis(400);
  const vote = { question_id: "q", user_id: "ok", normalized_cluster_id: "positive", submitted_at: submitted };

  beforeEach(() => {
    resetSocial("ok", "other");
    records.set("answer_clusters/empty", { question_id: "q", submission_count: 0 });
    for (const id of ["z-last", "positive"]) {
      records.set("answer_clusters/" + id, {
        question_id: "q", submission_count: 2, first_submission_at: submitted,
      });
    }
    records.set("submissions/accepted", vote);
  });

  it("only credits the first surviving vote and preserves the original aggregate on retry", async () => {
    records.set("submissions/blocked", {
      ...vote, user_id: "bad", moderation_status: "blocked", submitted_at: Timestamp.fromMillis(100),
    });
    records.set("submissions/duplicate", { ...vote, submitted_at: Timestamp.fromMillis(500) });
    records.set("submissions/gone", { ...vote, user_id: "gone", normalized_cluster_id: "empty" });
    records.set("user_aggregates/ok", { alltime_score: 9, vote_revision: "old" });
    await Promise.all([runScoreReveal(store, "q"), runScoreReveal(store, "q")]);
    await runScoreReveal(store, "q");
    const entries = [...records].filter(([key]) => key.startsWith("leaderboard_entries/"));
    expect(entries).toHaveLength(1);
    expect(entries[0][1]).toMatchObject({
      user_id: "ok", daily_rank: 1, rank_score_component: 1000, early_bird_component: 500,
    });
    expect(records.get("user_aggregates/ok")).toMatchObject({
      alltime_score: 1509, weekly_score: 1500, best_daily_rank: 1, num_called_it_wins: 1, vote_revision: "old",
    });
  });

  it("uses a single question query and counts earlier anonymous votes in arrival order", async () => {
    records.set("submissions/anonymous", { ...vote, user_id: null, submitted_at: Timestamp.fromMillis(150) });
    records.set("submissions/not-this-round", { ...vote, question_id: "other", user_id: "other" });
    const proto = Object.getPrototypeOf(adminFirestore.collection("submissions"));
    const where = vi.spyOn(proto, "where");
    try {
      await runScoreReveal(store, "q");
      expect(where).not.toHaveBeenCalledWith("user_id", "!=", null);
      expect(where).not.toHaveBeenCalledWith("normalized_cluster_id", "==", expect.anything());
      expect(records.get("user_aggregates/ok")?.alltime_score).toBe(1000);
      expect(records.has("user_aggregates/other")).toBe(false);
    } finally {
      where.mockRestore();
    }
  });

  it("never promotes the runner-up to winner when the original winner disappears", async () => {
    records.delete("answer_clusters/z-last");
    records.set("answer_clusters/positive", {
      ...records.get("answer_clusters/positive"), final_rank: 2,
    });
    await runScoreReveal(store, "q");
    expect(records.get("user_aggregates/ok")).toMatchObject({
      alltime_score: 1000, num_called_it_wins: 0,
    });
    expect(records.get("leaderboard_entries/rank-q-1")?.rank_score_tier).toBe("top3");
  });

  it("keeps an unranked overflow answer out of the frozen top 100 after every ranked answer is removed", async () => {
    records.delete("answer_clusters/z-last");
    await runScoreReveal(store, "q", 100);
    expect(records.get("leaderboard_entries/rank-q-1")?.rank_score_tier).toBe("top1pct");
    expect(records.get("user_aggregates/ok")?.num_called_it_wins).toBe(0);
  });

  it("reserves old random-key ranks even if the corresponding submissions disappeared or changed order", async () => {
    records.set("leaderboard_entries/legacy", { question_id: "q", user_id: "withdrawn", daily_rank: 1 });
    records.set("leaderboard_entries/another", { question_id: "q", user_id: "other", daily_rank: 3 });
    records.set("submissions/later", { ...vote, user_id: "other", submitted_at: Timestamp.fromMillis(500) });
    await runScoreReveal(store, "q");
    expect(records.get("user_aggregates/ok")?.best_daily_rank).toBe(4);
    expect(records.has("user_aggregates/other")).toBe(false);
    expect(records.get("leaderboard_entries/legacy")?.daily_rank).toBe(1);
    expect(records.get("leaderboard_entries/another")?.daily_rank).toBe(3);
  });

  it("never overwrites a rank claimed between the initial scan and a score transaction", async () => {
    const run = adminFirestore.runTransaction.getMockImplementation()!;
    const winner = { user_id: "other", question_id: "q", daily_rank: 1 };
    adminFirestore.runTransaction.mockImplementationOnce(async (work) => {
      records.set("leaderboard_entries/rank-q-1", winner);
      return run(work);
    });
    await expect(runScoreReveal(store, "q")).rejects.toThrow("document already exists");
    expect(records.has("user_aggregates/ok")).toBe(false);
    expect(records.get("leaderboard_entries/rank-q-1")).toEqual(winner);
    await runScoreReveal(store, "q");
    expect(records.get("user_aggregates/ok")?.best_daily_rank).toBe(2);
  });

  it.each(["pending", "deleted", "withdrawn", "another owner", "another question", "moderated", "anonymized"])
    ("revalidates each original vote before committing either write, %s", async (state) => {
      const run = adminFirestore.runTransaction.getMockImplementation()!;
      adminFirestore.runTransaction.mockImplementationOnce(async (work) => {
        if (state === "pending") records.set("users/ok", { deletion_pending: true });
        if (state === "deleted") { records.delete("users/ok"); deleted.add("ok"); }
        if (state === "withdrawn") records.delete("submissions/accepted");
        if (state === "another owner") records.set("submissions/accepted", { ...vote, user_id: "other" });
        if (state === "another question") records.set("submissions/accepted", { ...vote, question_id: "other" });
        if (state === "moderated") records.set("submissions/accepted", { ...vote, moderation_status: "blocked" });
        if (state === "anonymized") records.set("submissions/accepted", { ...vote, deleted_by_user_at: submitted });
        return run(work);
      });
      await runScoreReveal(store, "q");
      expect([...records.keys()].filter((k) =>
        k.startsWith("leaderboard_entries/") || k.startsWith("user_aggregates/"))).toEqual([]);
    });

  it("resumes a failed reveal without committing a partial or duplicate score", async () => {
    records.set("submissions/b", { ...vote, user_id: "other", submitted_at: Timestamp.fromMillis(500) });
    const run = adminFirestore.runTransaction.getMockImplementation()!;
    adminFirestore.runTransaction.mockImplementationOnce(run).mockImplementationOnce(async (work) =>
      run(async (tx) => { await work(tx); throw new Error("interrupted"); }));
    await expect(runScoreReveal(store, "q")).rejects.toThrow("interrupted");
    expect(records.get("user_aggregates/ok")?.alltime_score).toBe(1500);
    expect(records.has("user_aggregates/other")).toBe(false);
    await runScoreReveal(store, "q");
    expect(records.get("user_aggregates/ok")?.alltime_score).toBe(1500);
    expect(records.get("user_aggregates/other")?.best_daily_rank).toBe(2);
    expect([...records.keys()].filter((k) => k.startsWith("leaderboard_entries/"))).toHaveLength(2);
  });
});

// Emulator-backed; skipped automatically when FIRESTORE_EMULATOR_HOST is unset
// (default for the api/ unit-test run). Run with the emulator up to exercise.
const EMULATOR = process.env.FIRESTORE_EMULATOR_HOST;

let app: App;
let db: Firestore;

beforeAll(() => {
  if (!EMULATOR) return;
  app = initializeApp({ projectId: "relatably-test" }, "scoreRevealTest");
  db = getFirestore(app);
});

beforeEach(async () => {
  if (!EMULATOR) return;
  for (const c of ["questions", "answer_clusters", "submissions", "leaderboard_entries", "user_aggregates"]) {
    const snap = await db.collection(c).get();
    await Promise.all(snap.docs.map((d) => d.ref.delete()));
  }
});

afterAll(async () => {
  if (!EMULATOR) return;
  await deleteApp(app);
});

describe.skipIf(!EMULATOR)("runScoreReveal (emulator-backed)", () => {
  it("writes one leaderboard_entries doc per signed-in submitter with correct score components", async () => {
    const qid = "q-revealed-1";
    await db.collection("questions").doc(qid).set({
      text: "test",
      status: "revealed",
      source: "curated",
      created_at: Timestamp.now(),
    });

    const t0 = Timestamp.fromMillis(1_700_000_000_000);
    const t1 = Timestamp.fromMillis(1_700_000_001_000);
    const t2 = Timestamp.fromMillis(1_700_000_002_000);
    const t3 = Timestamp.fromMillis(1_700_000_003_000);
    const t4 = Timestamp.fromMillis(1_700_000_004_000);

    await db.collection("answer_clusters").doc("cluster-A").set({
      question_id: qid, canonical_text: "italy", submission_count: 5, first_submission_at: t0,
    });
    await db.collection("answer_clusters").doc("cluster-B").set({
      question_id: qid, canonical_text: "france", submission_count: 2, first_submission_at: t3,
    });

    await db.collection("submissions").doc("s-a-0").set({
      question_id: qid, user_id: null, normalized_cluster_id: "cluster-A", submitted_at: t0,
    });
    await db.collection("submissions").doc("s-a-1").set({
      question_id: qid, user_id: "user-1", normalized_cluster_id: "cluster-A", submitted_at: t1,
    });
    await db.collection("submissions").doc("s-a-2").set({
      question_id: qid, user_id: null, normalized_cluster_id: "cluster-A", submitted_at: t2,
    });
    await db.collection("submissions").doc("s-a-3").set({
      question_id: qid, user_id: null, normalized_cluster_id: "cluster-A", submitted_at: t3,
    });
    await db.collection("submissions").doc("s-a-4").set({
      question_id: qid, user_id: "user-2", normalized_cluster_id: "cluster-A", submitted_at: t4,
    });
    await db.collection("submissions").doc("s-b-0").set({
      question_id: qid, user_id: "user-3", normalized_cluster_id: "cluster-B", submitted_at: t3,
    });
    await db.collection("submissions").doc("s-b-1").set({
      question_id: qid, user_id: null, normalized_cluster_id: "cluster-B", submitted_at: t4,
    });

    await runScoreReveal(db, qid);

    const entries = await db.collection("leaderboard_entries").where("question_id", "==", qid).get();
    expect(entries.size).toBe(3);

    const byUser = new Map(entries.docs.map((d) => [d.data().user_id as string, d.data()]));

    const u1 = byUser.get("user-1")!;
    expect(u1.rank_score_component).toBe(1000);
    expect(u1.early_bird_component).toBe(0);
    expect(u1.score).toBe(1000);

    const u2 = byUser.get("user-2")!;
    expect(u2.rank_score_component).toBe(1000);
    expect(u2.early_bird_component).toBe(0);
    expect(u2.score).toBe(1000);

    const u3 = byUser.get("user-3")!;
    expect(u3.rank_score_component).toBe(500);
    expect(u3.early_bird_component).toBe(500);
    expect(u3.score).toBe(1000);
  });

  it("computes daily_rank by score desc, submitted_at asc tiebreak", async () => {
    const qid = "q-daily-rank-1";
    await db.collection("questions").doc(qid).set({
      text: "test", status: "revealed", source: "curated", created_at: Timestamp.now(),
    });
    await db.collection("answer_clusters").doc("c1").set({
      question_id: qid, canonical_text: "a", submission_count: 2,
      first_submission_at: Timestamp.fromMillis(1000),
    });
    await db.collection("answer_clusters").doc("c2").set({
      question_id: qid, canonical_text: "b", submission_count: 1,
      first_submission_at: Timestamp.fromMillis(2000),
    });
    await db.collection("submissions").doc("s1").set({
      question_id: qid, user_id: "user-A", normalized_cluster_id: "c1",
      submitted_at: Timestamp.fromMillis(1000),
    });
    await db.collection("submissions").doc("s2").set({
      question_id: qid, user_id: "user-B", normalized_cluster_id: "c1",
      submitted_at: Timestamp.fromMillis(1500),
    });
    await db.collection("submissions").doc("s3").set({
      question_id: qid, user_id: "user-C", normalized_cluster_id: "c2",
      submitted_at: Timestamp.fromMillis(2000),
    });

    await runScoreReveal(db, qid);

    const entries = await db
      .collection("leaderboard_entries")
      .where("question_id", "==", qid)
      .orderBy("daily_rank", "asc")
      .get();

    expect(entries.docs.map((d) => d.data().user_id)).toEqual(["user-A", "user-B", "user-C"]);
    expect(entries.docs[0].data().score).toBe(1500);
    expect(entries.docs[1].data().score).toBe(1000);
    expect(entries.docs[2].data().score).toBe(1000);
  });

  it("bumps user_aggregates correctly: alltime, weekly, called-it wins, best rank", async () => {
    const qid = "q-aggregates-1";
    await db.collection("questions").doc(qid).set({
      text: "test", status: "revealed", source: "curated", created_at: Timestamp.now(),
    });
    await db.collection("answer_clusters").doc("c1").set({
      question_id: qid, canonical_text: "a", submission_count: 1,
      first_submission_at: Timestamp.fromMillis(1000),
    });
    await db.collection("submissions").doc("s1").set({
      question_id: qid, user_id: "user-X", normalized_cluster_id: "c1",
      submitted_at: Timestamp.fromMillis(1000),
    });
    await db.collection("user_aggregates").doc("user-X").set({
      alltime_score: 42, weekly_score: 10, num_called_it_wins: 0, best_daily_rank: 99,
    });

    await runScoreReveal(db, qid);

    const agg = await db.collection("user_aggregates").doc("user-X").get();
    const data = agg.data()!;
    expect(data.alltime_score).toBe(42 + 1500);
    expect(data.weekly_score).toBe(10 + 1500);
    expect(data.num_called_it_wins).toBe(1);
    expect(data.best_daily_rank).toBe(1);
  });

  it("creates user_aggregates doc if it does not exist (first-time scorer)", async () => {
    const qid = "q-firstscore-1";
    await db.collection("questions").doc(qid).set({
      text: "test", status: "revealed", source: "curated", created_at: Timestamp.now(),
    });
    await db.collection("answer_clusters").doc("c1").set({
      question_id: qid, canonical_text: "a", submission_count: 1,
      first_submission_at: Timestamp.fromMillis(1000),
    });
    await db.collection("submissions").doc("s1").set({
      question_id: qid, user_id: "user-Y", normalized_cluster_id: "c1",
      submitted_at: Timestamp.fromMillis(1000),
    });

    await runScoreReveal(db, qid);

    const agg = await db.collection("user_aggregates").doc("user-Y").get();
    expect(agg.exists).toBe(true);
    const data = agg.data()!;
    expect(data.alltime_score).toBe(1500);
    expect(data.weekly_score).toBe(1500);
    expect(data.num_called_it_wins).toBe(1);
    expect(data.best_daily_rank).toBe(1);
  });

  it("is a no-op when there are no signed-in submissions", async () => {
    const qid = "q-noscore-1";
    await db.collection("questions").doc(qid).set({
      text: "test", status: "revealed", source: "curated", created_at: Timestamp.now(),
    });
    await db.collection("answer_clusters").doc("c1").set({
      question_id: qid, canonical_text: "a", submission_count: 1,
      first_submission_at: Timestamp.fromMillis(1000),
    });
    await db.collection("submissions").doc("s1").set({
      question_id: qid, user_id: null, normalized_cluster_id: "c1",
      submitted_at: Timestamp.fromMillis(1000),
    });

    await runScoreReveal(db, qid);

    const entries = await db.collection("leaderboard_entries").get();
    expect(entries.size).toBe(0);
  });
});
