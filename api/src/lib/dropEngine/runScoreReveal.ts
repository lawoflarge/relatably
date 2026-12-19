import { FieldValue, type Firestore, type Timestamp } from "firebase-admin/firestore";
import { computeDailyScore } from "./computeDailyScore";
import { isCounted } from "../votes";
import { writableAccount } from "../auth";
import { rankedClusters } from "./computeFinalRanks";

interface ClusterSummary {
  id: string;
  rank: number;
  submissionCount: number;
  firstSubmissionAt: Timestamp | null;
}

interface SignedSubmission {
  id: string;
  userId: string;
  clusterId: string;
  submittedAt: Timestamp;
}

/** Score each original submitter at most once, even after a partial cron retry. */
export async function runScoreReveal(
  firestore: Firestore,
  revealedQuestionId: string,
  frozenTop = 0,
): Promise<void> {
  const clustersSnap = await firestore
    .collection("answer_clusters")
    .where("question_id", "==", revealedQuestionId)
    .orderBy("submission_count", "desc")
    .get();

  const visible = rankedClusters(clustersSnap.docs.map((d) => {
    const data = d.data();
    return {
      id: d.id, submission_count: data.submission_count, firstSubmissionAt: data.first_submission_at,
      finalRank: Number.isSafeInteger(data.final_rank) && data.final_rank > 0 ? data.final_rank as number : null,
    };
  }));
  if (!visible.length) {
    console.log("scoreReveal: no clusters", { revealedQuestionId });
    return;
  }

  // Never close up gaps after withdrawals. An overflow answer stays outside
  // the archived places even if every ranked answer has since been deleted.
  const reservedRanks = visible.reduce((n, c) => Math.max(n, c.finalRank ?? 0), frozenTop);
  const clusters: ClusterSummary[] = visible.map((cluster, i) => ({
    id: cluster.id,
    rank: cluster.finalRank ?? reservedRanks + i + 1,
    submissionCount: cluster.submission_count,
    firstSubmissionAt: cluster.firstSubmissionAt ?? null,
  }));
  const totalClusters = clusters.length;
  const totalSubmissions = clusters.reduce((s, c) => s + c.submissionCount, 0);
  const clusterById = new Map(clusters.map((c) => [c.id, c]));

  // One question-only read uses the built-in index. Reuse anonymous votes for
  // arrival order, without fetching their answer text or device information.
  const submissions = await firestore.collection("submissions")
    .where("question_id", "==", revealedQuestionId)
    .select("user_id", "normalized_cluster_id", "submitted_at", "moderation_status", "deleted_by_user_at")
    .get();
  const votes = submissions.docs.map(doc => ({ id: doc.id, data: doc.data() }))
    .filter(({ data }) => isCounted(data.moderation_status) && data.submitted_at
      && clusterById.has(data.normalized_cluster_id))
    .sort((a, b) => a.data.submitted_at.seconds - b.data.submitted_at.seconds
      || a.data.submitted_at.nanoseconds - b.data.submitted_at.nanoseconds
      || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const arrivals = new Map<string, number>();
  const entriesByUser = new Map<string, {
    sub: SignedSubmission;
    result: ReturnType<typeof computeDailyScore>;
  }>();
  for (const { id, data } of votes) {
    const cluster = clusterById.get(data.normalized_cluster_id)!;
    const rankWithinCluster = (arrivals.get(cluster.id) ?? 0) + 1;
    arrivals.set(cluster.id, rankWithinCluster);
    const userId = data.user_id;
    if (typeof userId !== "string" || !userId || userId.includes("/")
        || data.deleted_by_user_at != null || entriesByUser.has(userId)) continue;

    const sub: SignedSubmission = { id, userId, clusterId: cluster.id, submittedAt: data.submitted_at };
    const isFirstGlobally = rankWithinCluster === 1 && cluster.firstSubmissionAt !== null
      && cluster.firstSubmissionAt.isEqual(sub.submittedAt);

    const result = computeDailyScore({
      clusterRank: cluster.rank,
      totalClusters,
      clusterCount: cluster.submissionCount,
      totalSubmissions,
      rankWithinCluster,
      isFirstGlobally,
    });

    entriesByUser.set(sub.userId, { sub, result });
  }

  if (!entriesByUser.size) return;

  // A retry can see a different order or no longer see a previously awarded
  // submission. Reserve the existing ranks before assigning any new ones.
  const entries = firestore.collection("leaderboard_entries");
  const questionEntries = entries.where("question_id", "==", revealedQuestionId);
  const awarded = await questionEntries.select("user_id", "daily_rank").get();
  let nextRank = 1;
  for (const doc of awarded.docs) {
    const { user_id, daily_rank } = doc.data();
    entriesByUser.delete(user_id);
    if (Number.isSafeInteger(daily_rank) && daily_rank > 0) nextRank = Math.max(nextRank, daily_rank + 1);
  }
  const ordered = [...entriesByUser.values()].sort((a, b) =>
    b.result.total - a.result.total || a.sub.submittedAt.toMillis() - b.sub.submittedAt.toMillis()
    || a.sub.id.localeCompare(b.sub.id));
  let scoredUsers = 0;
  for (const { sub, result } of ordered) {
    // Concurrent runs cannot award the same rank to different accounts.
    // A conflicting create leaves the round pending for a refreshed snapshot.
    const entryRef = entries.doc(`rank-${revealedQuestionId}-${nextRank}`);
    const submissionRef = firestore.collection("submissions").doc(sub.id);
    const aggregateRef = firestore.collection("user_aggregates").doc(sub.userId);
    const rank = await firestore.runTransaction(async (tx) => {
      if (!await writableAccount(tx, sub.userId, firestore)) return null;
      const vote = (await tx.get(submissionRef)).data();
      if (!vote || vote.user_id !== sub.userId || vote.question_id !== revealedQuestionId
          || vote.normalized_cluster_id !== sub.clusterId || vote.deleted_by_user_at != null
          || !vote.submitted_at?.isEqual(sub.submittedAt) || !isCounted(vote.moderation_status)) {
        return null;
      }

      // Serialize concurrent attempts on this account. The query also honors
      // earlier, randomly keyed entries without requiring a data migration.
      const current = (await tx.get(aggregateRef)).data() ?? {};
      const prior = await tx.get(questionEntries.where("user_id", "==", sub.userId).limit(1));
      if (!prior.empty) {
        const previousRank = prior.docs[0].data().daily_rank;
        return Number.isSafeInteger(previousRank) && previousRank > 0 ? previousRank : nextRank;
      }

      const now = FieldValue.serverTimestamp();
      tx.create(entryRef, {
        user_id: sub.userId,
        question_id: revealedQuestionId,
        score: result.total,
        rank_score_component: result.rankScore.points,
        rank_score_tier: result.rankScore.tier,
        early_bird_component: result.earlyBird.points,
        early_bird_tier: result.earlyBird.tier,
        daily_rank: nextRank,
        submitted_at: sub.submittedAt,
        created_at: now,
      });
      const calledIt = result.rankScore.tier === "verdict" && result.earlyBird.tier === "first";
      tx.set(aggregateRef, {
        alltime_score: (current.alltime_score ?? 0) + result.total,
        weekly_score: (current.weekly_score ?? 0) + result.total,
        weekly_score_calculated_at: now,
        num_called_it_wins: (current.num_called_it_wins ?? 0) + (calledIt ? 1 : 0),
        best_daily_rank: Math.min(current.best_daily_rank ?? nextRank, nextRank),
        updated_at: now,
      }, { merge: true });
      return nextRank;
    });
    if (rank != null) {
      nextRank = Math.max(nextRank, rank + 1);
      scoredUsers += 1;
    }
  }

  console.log("scoreReveal: done", {
    revealedQuestionId,
    scoredUsers,
    totalSubmissions,
    totalClusters,
  });
}
