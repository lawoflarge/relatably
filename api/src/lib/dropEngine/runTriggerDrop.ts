import { AggregateField, FieldValue, Timestamp, type Firestore } from "firebase-admin/firestore";
import type { Messaging } from "firebase-admin/messaging";
import { computeFinalRanks } from "./computeFinalRanks";
import { hasVotes } from "../votes";
import { runScoreReveal } from "./runScoreReveal";
import { runFanoutPush } from "./runFanoutPush";
import { getKillSwitch } from "../remoteConfig";

const TOP_N_TO_RANK = 100;
const MAX_PENDING_ROUNDS = 3;

export interface TriggerDropResult {
  dropped: number;
  revealed: number;
  fanoutSent: number;
  fanoutFailed: number;
}

// A timestamp doubles as the pending marker and the single-field queue order.
// Firestore excludes documents without the ordered field, including completed rounds.
async function resumeScores(firestore: Firestore) {
  const pending = await firestore.collection("questions")
    .orderBy("scoring_pending_at", "asc").limit(MAX_PENDING_ROUNDS).get();
  for (const question of pending.docs) {
    if (question.data().status !== "revealed") continue;
    const version = { lastUpdateTime: question.updateTime };
    try {
      await runScoreReveal(firestore, question.id, TOP_N_TO_RANK);
      await question.ref.update({ scoring_pending_at: FieldValue.delete() }, version);
    } catch {
      // A stale runner cannot put an already completed round back in the queue.
      // Moving failures to the end prevents one bad round from starving later ones.
      await question.ref.update({ scoring_pending_at: FieldValue.serverTimestamp() }, version).catch(() => {});
      console.error("triggerDrop: score retry deferred", { questionId: question.id });
    }
  }
}

export async function runTriggerDrop(
  firestore: Firestore,
  messagingClient: Messaging,
  now: Date,
): Promise<TriggerDropResult> {
  const result: TriggerDropResult = {
    dropped: 0,
    revealed: 0,
    fanoutSent: 0,
    fanoutFailed: 0,
  };

  const dueSnap = await firestore
    .collection("questions")
    .where("status", "==", "scheduled")
    .where("scheduled_drop_at", "<=", Timestamp.fromDate(now))
    .orderBy("scheduled_drop_at", "asc")
    .get();

  const fanoutEnabled = !dueSnap.empty && await getKillSwitch("fanout_enabled", true);

  for (const dueDoc of dueSnap.docs) {
    try {
      // Commit the reveal and its ranks together so a concurrent last-vote
      // deletion can retry the entire snapshot before the question closes.
      const transition = await firestore.runTransaction(async (tx) => {
        // A concurrent invocation may have claimed or rescheduled this question.
        const due = (await tx.get(dueDoc.ref)).data();
        if (due?.status !== "scheduled" || !due.scheduled_drop_at
            || due.scheduled_drop_at.toMillis() > now.getTime()) return null;
        const liveSnap = await tx.get(
          firestore.collection("questions").where("status", "==", "live").limit(1),
        );
        if (liveSnap.empty) {
          tx.update(dueDoc.ref, { status: "live" });
          return { text: due.text, revealedQuestionId: null };
        }
        const live = liveSnap.docs[0];
        const clusters = firestore.collection("answer_clusters");
        const byQuestion = clusters.where("question_id", "==", live.id);
        const snapshot = await tx.get(
          byQuestion.orderBy("submission_count", "desc").limit(TOP_N_TO_RANK + 1),
        );
        let selected = snapshot.docs.slice(0, TOP_N_TO_RANK);
        const cutoff = selected.at(-1)?.data().submission_count;
        if (hasVotes(cutoff) && snapshot.docs[TOP_N_TO_RANK]?.data().submission_count === cutoff) {
          // A descending count query also breaks ties by descending ID. If
          // a tie straddles the cutoff, fill those spots in default ID order.
          const ahead = selected.filter((d) => d.data().submission_count !== cutoff);
          const tied = await tx.get(
            byQuestion.where("submission_count", "==", cutoff).limit(TOP_N_TO_RANK - ahead.length),
          );
          selected = [...ahead, ...tied.docs];
        }
        // Only overflow rounds need an aggregate index scan. Keep the denominator
        // in this transaction so it reflects exactly the same votes as the ranks.
        let allVotes: number | undefined;
        if (hasVotes(snapshot.docs[TOP_N_TO_RANK]?.data().submission_count)) {
          const totals = await tx.get(
            byQuestion.where("submission_count", ">", 0).orderBy("submission_count", "desc")
              .aggregate({ votes: AggregateField.sum("submission_count") }),
          );
          allVotes = totals.data().votes;
        }
        const ranks = computeFinalRanks(
          selected.map((d) => ({
            id: d.id,
            submission_count: d.data().submission_count,
          })),
          allVotes,
        );
        tx.update(live.ref, { status: "revealed", scoring_pending_at: FieldValue.serverTimestamp() });
        tx.update(dueDoc.ref, { status: "live" });
        for (const { id, ...rank } of ranks) {
          tx.update(clusters.doc(id), rank);
        }
        return { text: due.text, revealedQuestionId: live.id };
      });
      if (!transition) continue;
      const { text, revealedQuestionId } = transition;
      if (revealedQuestionId) result.revealed += 1;
      result.dropped += 1;

      // Fanout was a separate onDocumentUpdated trigger
      //    in firebase/functions/src/fanoutPush.ts; now part of this run.
      if (fanoutEnabled) {
        const fanout = await runFanoutPush(firestore, messagingClient, {
          questionId: dueDoc.id,
          before: { status: "scheduled", text },
          after: { status: "live", text },
        });
        result.fanoutSent += fanout.sent;
        result.fanoutFailed += fanout.failed;
      }

      console.log("triggerDrop: dropped", {
        newLiveQuestionId: dueDoc.id,
        revealedQuestionId,
      });
    } catch (err) {
      // Per-iteration error isolation: log and keep going. Original Cloud
      // Function relied on retry-the-whole-trigger; with one synchronous
      // cron run we have to recover within the request.
      console.error("triggerDrop: per-iteration failure (continuing)", {
        questionId: dueDoc.id,
        error: (err as Error).message,
      });
    }
  }

  // A scorer failure must not block opening or notifying the next question.
  // This also runs when the existing cron finds no newly scheduled drop.
  await resumeScores(firestore);
  return result;
}
