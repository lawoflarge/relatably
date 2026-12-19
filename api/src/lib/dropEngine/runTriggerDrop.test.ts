import { describe, it, expect, vi, beforeAll, beforeEach, afterAll } from "vitest";
import { initializeApp, deleteApp, type App } from "firebase-admin/app";
import { FieldValue, getFirestore, Timestamp, type Firestore } from "firebase-admin/firestore";
import type { Messaging } from "firebase-admin/messaging";

// ---- Mocked-in-isolation tests (always run) -----------------------------
// These cover the new behaviors introduced by the api/ port:
//   * fanout_enabled kill-switch gating
//   * per-iteration error isolation (one failure doesn't skip next due q)

const { getKillSwitchMock, runScoreRevealMock, runFanoutPushMock } = vi.hoisted(() => ({
  getKillSwitchMock: vi.fn(),
  runScoreRevealMock: vi.fn(),
  runFanoutPushMock: vi.fn(),
}));

vi.mock("../remoteConfig", () => ({
  getKillSwitch: getKillSwitchMock,
}));
vi.mock("./runScoreReveal", () => ({
  runScoreReveal: runScoreRevealMock,
}));
vi.mock("./runFanoutPush", () => ({
  runFanoutPush: runFanoutPushMock,
}));

import { runTriggerDrop } from "./runTriggerDrop";

// Fanout is mocked above, so these tests never touch Firebase Messaging.
const messaging = { sendEachForMulticast: vi.fn() } as unknown as Messaging;

function makeDueDoc(id: string, text: string) {
  const data = { status: "scheduled", text, scheduled_drop_at: Timestamp.fromMillis(0) };
  return { id, ref: { id }, data: () => data };
}

function pendingQuestion(id: string) {
  return {
    id,
    data: () => ({ status: "revealed" }),
    updateTime: Timestamp.fromMillis(1),
    ref: { id, update: vi.fn().mockResolvedValue(undefined) },
  };
}

function makeFirestoreWithDue(dueDocs: ReturnType<typeof makeDueDoc>[], opts?: {
  liveDocId?: string;
  clusterDocs?: { id: string; submission_count: number }[];
  pending?: string[];
}) {
  const liveDocs = opts?.liveDocId ? [{ id: opts.liveDocId, ref: { id: opts.liveDocId } }] : [];
  const clusterDocs = (opts?.clusterDocs ?? []).map((c) => ({
    id: c.id,
    data: () => ({ submission_count: c.submission_count }),
  }));
  const pending = new Map((opts?.pending ?? []).map(id => [id, pendingQuestion(id)]));
  const pendingLimit = vi.fn();
  const updateRank = vi.fn((ref: { id: string }, data: { status?: string }) => {
    if (data.status === "revealed" && "scoring_pending_at" in data) {
      pending.set(ref.id, pendingQuestion(ref.id));
    }
    const due = dueDocs.find(doc => doc.ref === ref);
    if (data.status === "live" && due) due.data().status = "live";
  });
  const totals = { data: () => ({ votes: clusterDocs.reduce((sum, doc) =>
    sum + Math.max(0, doc.data().submission_count), 0) }) };
  const aggregate = vi.fn(() => totals);
  const clusterLimit = vi.fn().mockReturnThis();
  const clusterWhere = vi.fn().mockReturnThis();
  const firestore = {
    updateRank, aggregate, clusterLimit, clusterWhere, pending, pendingLimit,
    collection: vi.fn((name: string) => {
      if (name === "questions") {
        let pendingQuery = false;
        let max = Infinity;
        const query = {
          where: vi.fn().mockReturnThis(),
          orderBy: vi.fn(),
          limit: vi.fn(),
          get: vi.fn(async () => pendingQuery
            ? { docs: [...pending.values()].slice(0, max) }
            : { empty: dueDocs.length === 0, docs: dueDocs }),
        };
        query.orderBy.mockImplementation((field: string) => {
          pendingQuery = field === "scoring_pending_at";
          return query;
        });
        query.limit.mockImplementation((n: number) => {
          if (pendingQuery) pendingLimit(n);
          max = n;
          return query;
        });
        return query;
      }
      if (name === "answer_clusters") {
        return {
          where: clusterWhere, aggregate,
          orderBy: vi.fn().mockReturnThis(),
          limit: clusterLimit,
          get: vi.fn().mockResolvedValue({ docs: clusterDocs }),
          doc: vi.fn((id: string) => ({ id })),
        };
      }
      throw new Error("unexpected collection " + name);
    }),
    runTransaction: vi.fn(async (cb) => {
      const replies = [
        { empty: !liveDocs.length, docs: liveDocs },
        { docs: clusterDocs.slice(0, 101) },
        { docs: clusterDocs.slice(-1) },
      ];
      const tx = {
        get: vi.fn(async (ref: unknown) => ref === totals ? totals
          : dueDocs.find(doc => doc.ref === ref) ?? replies.shift()),
        update: updateRank,
      };
      return await cb(tx);
    }),
    batch: vi.fn(() => ({
      update: vi.fn(),
      commit: vi.fn().mockResolvedValue(undefined),
    })),
  };

  return firestore as typeof firestore & Firestore;
}

describe("runTriggerDrop (mocked)", () => {
  beforeEach(() => {
    getKillSwitchMock.mockReset();
    runScoreRevealMock.mockReset();
    runFanoutPushMock.mockReset();
    runFanoutPushMock.mockResolvedValue({ sent: 0, failed: 0, batches: 0 });
    runScoreRevealMock.mockResolvedValue(undefined);
  });

  it("returns zero counts when no due questions", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    const fs = makeFirestoreWithDue([]);

    const r = await runTriggerDrop(fs, messaging, new Date());
    expect(r).toEqual({ dropped: 0, revealed: 0, fanoutSent: 0, fanoutFailed: 0 });
    expect(runFanoutPushMock).not.toHaveBeenCalled();
  });

  it("calls runFanoutPush after status flip when fanout_enabled is true", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    runFanoutPushMock.mockResolvedValue({ sent: 42, failed: 1, batches: 1 });
    const due = makeDueDoc("q-new", "the question text");
    const fs = makeFirestoreWithDue([due]);

    const r = await runTriggerDrop(fs, messaging, new Date());

    expect(runFanoutPushMock).toHaveBeenCalledTimes(1);
    expect(runFanoutPushMock.mock.calls[0][2]).toEqual({
      questionId: "q-new",
      before: { status: "scheduled", text: "the question text" },
      after: { status: "live", text: "the question text" },
    });
    expect(r.dropped).toBe(1);
    expect(r.fanoutSent).toBe(42);
    expect(r.fanoutFailed).toBe(1);
  });

  it("does NOT call runFanoutPush when fanout_enabled kill-switch is false", async () => {
    getKillSwitchMock.mockImplementation(async (key: string, fallback: unknown) => {
      if (key === "fanout_enabled") return false;
      return fallback;
    });
    const due = makeDueDoc("q-new", "the question text");
    const fs = makeFirestoreWithDue([due]);

    const r = await runTriggerDrop(fs, messaging, new Date());

    expect(runFanoutPushMock).not.toHaveBeenCalled();
    expect(r.dropped).toBe(1);
    expect(r.fanoutSent).toBe(0);
    expect(r.fanoutFailed).toBe(0);
  });

  it("isolates per-iteration failures: one runFanoutPush throw doesn't skip the next due question", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    // First call throws, second succeeds.
    runFanoutPushMock
      .mockRejectedValueOnce(new Error("FCM API down"))
      .mockResolvedValueOnce({ sent: 5, failed: 0, batches: 1 });

    const due1 = makeDueDoc("q-1", "first");
    const due2 = makeDueDoc("q-2", "second");
    const fs = makeFirestoreWithDue([due1, due2]);

    const r = await runTriggerDrop(fs, messaging, new Date());

    expect(runFanoutPushMock).toHaveBeenCalledTimes(2);
    // Both due docs got their status flip attempt
    expect(fs.updateRank).toHaveBeenCalledWith(due1.ref, { status: "live" });
    expect(fs.updateRank).toHaveBeenCalledWith(due2.ref, { status: "live" });
    // First iteration aborted at the fanout step (after dropped++), second
    // succeeded fully. Order: dropped++ then fanout, so dropped count = 2.
    expect(r.dropped).toBe(2);
    expect(r.fanoutSent).toBe(5);
  });

  it("opens the successor atomically and resumes failed scoring on an idle run", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    runScoreRevealMock.mockRejectedValueOnce(new Error("score write interrupted"));
    const due = makeDueDoc("new", "next");
    const fs = makeFirestoreWithDue([due], { liveDocId: "old" });

    const first = await runTriggerDrop(fs, messaging, new Date());
    expect(first).toMatchObject({ revealed: 1, dropped: 1 });
    expect(fs.runTransaction).toHaveBeenCalledTimes(1);
    expect(fs.updateRank).toHaveBeenCalledWith({ id: "old" }, {
      status: "revealed", scoring_pending_at: FieldValue.serverTimestamp(),
    });
    expect(fs.updateRank).toHaveBeenCalledWith(due.ref, { status: "live" });
    const old = fs.pending.get("old")!;
    expect(old.ref.update).toHaveBeenCalledExactlyOnceWith(
      { scoring_pending_at: FieldValue.serverTimestamp() }, { lastUpdateTime: old.updateTime },
    );

    const idle = makeFirestoreWithDue([], { pending: ["old"] });
    const retry = await runTriggerDrop(idle, messaging, new Date());
    expect(retry).toEqual({ revealed: 0, dropped: 0, fanoutSent: 0, fanoutFailed: 0 });
    expect(runFanoutPushMock).toHaveBeenCalledTimes(1);
    expect(runScoreRevealMock.mock.calls.map(args => args[1])).toEqual(["old", "old"]);
    const retried = idle.pending.get("old")!;
    expect(retried.ref.update).toHaveBeenCalledExactlyOnceWith(
      { scoring_pending_at: FieldValue.delete() }, { lastUpdateTime: retried.updateTime },
    );
  });

  it("bounds retries and leaves other rounds recoverable despite a failed score", async () => {
    runScoreRevealMock.mockRejectedValueOnce(new Error("transient error"));
    const fs = makeFirestoreWithDue([], { pending: ["a", "b", "c", "d"] });
    await runTriggerDrop(fs, messaging, new Date());
    expect(fs.pendingLimit).toHaveBeenCalledWith(3);
    expect(runScoreRevealMock.mock.calls.map(args => args[1])).toEqual(["a", "b", "c"]);
    expect(fs.pending.get("b")!.ref.update).toHaveBeenCalledWith(
      { scoring_pending_at: FieldValue.delete() }, expect.anything(),
    );
    expect(fs.pending.get("d")!.ref.update).not.toHaveBeenCalled();
  });

  it("cannot requeue a completed round using an outdated snapshot", async () => {
    const fs = makeFirestoreWithDue([], { pending: ["old"] });
    const old = fs.pending.get("old")!;
    old.ref.update.mockRejectedValue(new Error("stale snapshot"));
    await runTriggerDrop(fs, messaging, new Date());
    expect(old.ref.update.mock.calls).toEqual([
      [{ scoring_pending_at: FieldValue.delete() }, { lastUpdateTime: old.updateTime }],
      [{ scoring_pending_at: FieldValue.serverTimestamp() }, { lastUpdateTime: old.updateTime }],
    ]);
  });

  it("ignores a stale scheduled snapshot after another invocation or a reschedule", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    const claimed = makeDueDoc("claimed", "first");
    const moved = makeDueDoc("later", "second");
    claimed.data().status = "live";
    moved.data().scheduled_drop_at = Timestamp.fromMillis(1234);
    const fs = makeFirestoreWithDue([claimed, moved], { liveDocId: "old" });
    const result = await runTriggerDrop(fs, messaging, new Date(123));
    expect(result).toMatchObject({ revealed: 0, dropped: 0 });
    expect(fs.updateRank).not.toHaveBeenCalled();
    expect(runScoreRevealMock).not.toHaveBeenCalled();
    expect(runFanoutPushMock).not.toHaveBeenCalled();
  });

  it("calls runScoreReveal when there is a previous live question", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    const due = makeDueDoc("q-new", "next");
    const fs = makeFirestoreWithDue([due], {
      liveDocId: "q-prev",
      clusterDocs: [
        { id: "c1", submission_count: 100 },
        { id: "c2", submission_count: 50 },
        { id: "removed", submission_count: 0 },
      ],
    });

    const r = await runTriggerDrop(fs, messaging, new Date());

    // The rank reads and status write share a single snapshot. Deletion of
    // a final vote can retry the transaction without orphaning the reveal.
    expect(fs.updateRank).toHaveBeenCalledTimes(4);
    expect(fs.aggregate).not.toHaveBeenCalled();
    expect(fs.updateRank).toHaveBeenCalledWith(
      { id: "c1" }, { final_rank: 1, final_pct_of_total: 100 / 150 },
    );
    expect(fs.updateRank).toHaveBeenCalledWith(
      { id: "c2" }, { final_rank: 2, final_pct_of_total: 50 / 150 },
    );
    expect(fs.batch).not.toHaveBeenCalled();
    expect(runScoreRevealMock).toHaveBeenCalledTimes(1);
    expect(runScoreRevealMock).toHaveBeenCalledWith(fs, "q-prev", 100);
    expect(r.revealed).toBe(1);
    expect(r.dropped).toBe(1);
  });

  it("keeps the ascending ID tie break even when three answers tie for the last archive spot", async () => {
    const fs = makeFirestoreWithDue([makeDueDoc("new", "next")], {
      liveDocId: "previous",
      clusterDocs: [
        ...Array.from({ length: 99 }, (_, i) => ({ id: "c" + i, submission_count: 2 })),
        // The descending count query sees z and y at positions 100 and 101.
        // Its first page misses a. The equality query returns a first.
        ...["z", "y", "a"].map((id) => ({ id, submission_count: 1 })),
      ],
    });
    await runTriggerDrop(fs, messaging, new Date());
    expect(fs.clusterLimit).toHaveBeenNthCalledWith(1, 101);
    expect(fs.clusterWhere).toHaveBeenCalledWith("submission_count", "==", 1);
    expect(fs.clusterLimit).toHaveBeenNthCalledWith(2, 1);
    expect(fs.updateRank).toHaveBeenCalledTimes(102);
    expect(fs.aggregate).toHaveBeenCalledTimes(1);
    expect(fs.clusterWhere).toHaveBeenCalledWith("submission_count", ">", 0);
    expect(fs.updateRank).toHaveBeenCalledWith({ id: "a" }, { final_rank: 100, final_pct_of_total: 1 / 201 });
  });

  it("includes votes outside the top 100 without fetching all the extra clusters", async () => {
    const fs = makeFirestoreWithDue([makeDueDoc("new", "next")], {
      liveDocId: "previous",
      clusterDocs: [
        ...Array.from({ length: 100 }, (_, i) => ({ id: "top-" + i, submission_count: 2 })),
        ...Array.from({ length: 50 }, (_, i) => ({ id: "extra-" + i, submission_count: 1 })),
        { id: "removed", submission_count: 0 },
      ],
    });
    await runTriggerDrop(fs, messaging, new Date());
    expect(fs.clusterLimit).toHaveBeenCalledExactlyOnceWith(101);
    expect(fs.aggregate).toHaveBeenCalledTimes(1);
    expect(fs.updateRank).toHaveBeenCalledTimes(102);
    expect(fs.updateRank).toHaveBeenCalledWith({ id: "top-0" }, { final_rank: 1, final_pct_of_total: 2 / 250 });
  });

  it("skips runScoreReveal on first-ever drop (no previous live)", async () => {
    getKillSwitchMock.mockResolvedValue(true);
    const due = makeDueDoc("q-first", "first ever");
    const fs = makeFirestoreWithDue([due]); // no liveDocId

    const r = await runTriggerDrop(fs, messaging, new Date());

    expect(runScoreRevealMock).not.toHaveBeenCalled();
    expect(r.revealed).toBe(0);
    expect(r.dropped).toBe(1);
  });
});

// ---- Emulator-backed tests (skipped when emulator is not running) -------
// Direct port of firebase/functions/src/triggerDrop.test.ts. Run by setting
// FIRESTORE_EMULATOR_HOST=localhost:8080 and starting the emulator.

const EMULATOR = process.env.FIRESTORE_EMULATOR_HOST;

let emuApp: App;
let emuDb: Firestore;

beforeAll(() => {
  if (!EMULATOR) return;
  emuApp = initializeApp({ projectId: "relatably-test" }, "triggerDropTest");
  emuDb = getFirestore(emuApp);
});

afterAll(async () => {
  if (!EMULATOR) return;
  await deleteApp(emuApp);
});

describe.skipIf(!EMULATOR)("runTriggerDrop (emulator-backed)", () => {
  beforeEach(async () => {
    for (const col of ["questions", "answer_clusters"]) {
      const snap = await emuDb.collection(col).get();
      await Promise.all(snap.docs.map((d) => d.ref.delete()));
    }
    // Suppress fanout for emulator tests — we're verifying drop algo, not push.
    getKillSwitchMock.mockImplementation(async (key: string, fallback: unknown) => {
      if (key === "fanout_enabled") return false;
      return fallback;
    });
    runScoreRevealMock.mockResolvedValue(undefined);
  });

  it("flips previous live → revealed and scheduled → live", async () => {
    const now = new Date(Date.UTC(2026, 4, 8, 14, 0, 0));

    await emuDb.collection("questions").doc("q-prev").set({
      text: "yesterday",
      status: "live",
      source: "curated",
      created_at: new Date("2026-05-07T00:00:00Z"),
    });
    await emuDb.collection("questions").doc("q-next").set({
      text: "today",
      status: "scheduled",
      source: "curated",
      created_at: new Date("2026-05-08T00:00:00Z"),
      scheduled_drop_at: Timestamp.fromDate(new Date(now.getTime() - 60 * 1000)),
    });

    await runTriggerDrop(emuDb, messaging, now);

    const prev = (await emuDb.collection("questions").doc("q-prev").get()).data();
    const next = (await emuDb.collection("questions").doc("q-next").get()).data();
    expect(prev?.status).toBe("revealed");
    expect(next?.status).toBe("live");
  });

  it("skips questions whose scheduled_drop_at is still in the future", async () => {
    const now = new Date(Date.UTC(2026, 4, 8, 14, 0, 0));

    await emuDb.collection("questions").doc("q-future").set({
      text: "future",
      status: "scheduled",
      source: "curated",
      created_at: new Date("2026-05-08T00:00:00Z"),
      scheduled_drop_at: Timestamp.fromDate(new Date(now.getTime() + 60 * 60 * 1000)),
    });

    await runTriggerDrop(emuDb, messaging, now);

    const after = (await emuDb.collection("questions").doc("q-future").get()).data();
    expect(after?.status).toBe("scheduled");
  });

  it("computes final_rank and final_pct_of_total for top-100 clusters of revealed question", async () => {
    const now = new Date(Date.UTC(2026, 4, 8, 14, 0, 0));

    await emuDb.collection("questions").doc("q-prev").set({
      text: "yesterday",
      status: "live",
      source: "curated",
      created_at: new Date("2026-05-07T00:00:00Z"),
    });
    await emuDb.collection("questions").doc("q-next").set({
      text: "today",
      status: "scheduled",
      source: "curated",
      created_at: new Date("2026-05-08T00:00:00Z"),
      scheduled_drop_at: Timestamp.fromDate(new Date(now.getTime() - 60 * 1000)),
    });

    const clusters: { id: string; count: number }[] = [
      { id: "c-200", count: 200 },
      { id: "c-150", count: 150 },
      { id: "c-100", count: 100 },
    ];
    for (const c of clusters) {
      await emuDb.collection("answer_clusters").doc(c.id).set({
        question_id: "q-prev",
        canonical_text: c.id,
        submission_count: c.count,
        first_submission_at: new Date("2026-05-07T01:00:00Z"),
      });
    }

    await runTriggerDrop(emuDb, messaging, now);

    const c200 = (await emuDb.collection("answer_clusters").doc("c-200").get()).data();
    const c150 = (await emuDb.collection("answer_clusters").doc("c-150").get()).data();
    const c100 = (await emuDb.collection("answer_clusters").doc("c-100").get()).data();
    expect(c200?.final_rank).toBe(1);
    expect(c150?.final_rank).toBe(2);
    expect(c100?.final_rank).toBe(3);
    expect(c200?.final_pct_of_total).toBeCloseTo(200 / 450, 5);
  });

  it("succeeds when there is no previous live question (first-ever drop)", async () => {
    const now = new Date(Date.UTC(2026, 4, 8, 14, 0, 0));

    await emuDb.collection("questions").doc("q-first").set({
      text: "first ever",
      status: "scheduled",
      source: "curated",
      created_at: new Date("2026-05-08T00:00:00Z"),
      scheduled_drop_at: Timestamp.fromDate(new Date(now.getTime() - 60 * 1000)),
    });

    await runTriggerDrop(emuDb, messaging, now);

    const first = (await emuDb.collection("questions").doc("q-first").get()).data();
    expect(first?.status).toBe("live");
  });
});
