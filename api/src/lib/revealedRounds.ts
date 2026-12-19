import { FieldPath, Timestamp, type DocumentData, type Transaction } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { hasVotes } from "@/lib/votes";

type Round = { id: string; text: string; playedAt: Timestamp };
type Boundary = [Timestamp] | [Timestamp, string];

export function isQuestionId(id: unknown): id is string {
  return typeof id === "string" && /^[A-Za-z0-9_-]{1,256}$/.test(id) && !/^__.*__$/.test(id);
}

export function revealedRound(id: string, data?: DocumentData): Round | null {
  if (!isQuestionId(id) || /^demo-/i.test(id) || data?.source === "demo_reviewer"
      || data?.status !== "revealed" || typeof data.text !== "string" || !data.text.trim()) return null;

  // Direct links to historical questions may predate scheduled drops.
  const playedAt = data.scheduled_drop_at ?? data.created_at;
  return playedAt instanceof Timestamp ? { id, text: data.text, playedAt } : null;
}

function encodeCursor(at: Timestamp, id: string) {
  return Buffer.from(JSON.stringify([at.seconds, at.nanoseconds, id])).toString("base64url");
}

export function archiveBoundary(raw: string): Boundary | null {
  try {
    // Older clients may still have the ISO date returned before the rollout.
    if (/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(raw)) {
      const date = new Date(raw);
      return date.toISOString() === raw ? [Timestamp.fromDate(date)] : null;
    }
    if (!/^[A-Za-z0-9_-]{1,512}$/.test(raw)) return null;
    const values: unknown = JSON.parse(Buffer.from(raw, "base64url").toString("utf8"));
    if (!Array.isArray(values) || values.length !== 3) return null;
    const [seconds, nanos, id] = values;
    if (!Number.isSafeInteger(seconds) || !Number.isSafeInteger(nanos) || !isQuestionId(id)) return null;
    const at = new Timestamp(seconds, nanos);
    return encodeCursor(at, id) === raw ? [at, id] : null;
  } catch {
    return null;
  }
}

// The single-field schedule index already ends in the document ID in the
// same direction. Do not mix in a status filter requiring a new index.
export async function revealedPage(limit: number, after?: Boundary, tx?: Transaction) {
  const now = Timestamp.now();
  const base = adminFirestore.collection("questions")
    .orderBy("scheduled_drop_at", "desc").orderBy(FieldPath.documentId(), "desc");
  let query = after && after[0] <= now ? base.startAfter(...after) : base.startAfter(now);
  const rounds: Round[] = [];
  let next: string | null = null;
  // Skip the current live round on page one. Bound reads even if a large
  // backlog is still pending. A filtered page can resume at the last scan.
  for (const size of [limit + (after ? 0 : 1), 4, 8]) {
    const batch = query.limit(size);
    const { docs } = tx ? await tx.get(batch) : await batch.get();
    const last = docs.at(-1);
    for (const doc of docs) {
      const row = revealedRound(doc.id, doc.data());
      if (!row) continue;
      rounds.push(row);
      if (rounds.length === limit) {
        next = doc === last && docs.length < size ? null : encodeCursor(row.playedAt, row.id);
        return { rounds, next };
      }
    }
    if (!last || docs.length < size) return { rounds, next: null };
    const at = last.data().scheduled_drop_at;
    if (!(at instanceof Timestamp) || !isQuestionId(last.id)) return { rounds, next: null };
    next = encodeCursor(at, last.id);
    query = base.startAfter(last);
  }
  return { rounds, next };
}

// Use the same answers in tiles, details and yesterday's reveal. Keep frozen
// ranks when a winner disappears. One legacy row must not break iOS decoding.
export async function rankedAnswers(questionId: string, limit: number) {
  const snapshot = await adminFirestore.collection("answer_clusters")
    .where("question_id", "==", questionId)
    .orderBy("final_rank", "asc")
    .limit(limit)
    .get();

  return snapshot.docs.flatMap((doc) => {
    const { canonical_text, submission_count, final_rank, final_pct_of_total } = doc.data();
    if (/^demo-/i.test(doc.id) || !hasVotes(submission_count)
        || typeof canonical_text !== "string" || !canonical_text.trim()
        || !Number.isSafeInteger(final_rank) || final_rank < 1
        || !Number.isFinite(final_pct_of_total) || final_pct_of_total < 0 || final_pct_of_total > 1) return [];
    return [{ id: doc.id, canonical_text, submission_count, final_rank, final_pct_of_total }];
  });
}
