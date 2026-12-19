import type { DocumentSnapshot, Transaction } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { revealedPage } from "@/lib/revealedRounds";
import { isPlayer, limitSocial, relationships, socialJSON, visibleProfiles } from "@/lib/social";

export const dynamic = "force-dynamic";

const MAX_LIMIT = 100;
const FIRESTORE_IN_CAP = 30;
type Period = "daily" | "weekly" | "alltime";
type Score = { user_id: string; score: number; daily_rank?: number };

async function latestQuestion(tx: Transaction) {
  const { rounds } = await revealedPage(1, undefined, tx);
  return rounds[0]?.id ?? null;
}

function readScore(doc: DocumentSnapshot, period: Period): Score[] {
  const data = doc.data();
  if (!data || /^demo-/i.test(doc.id)) return [];
  const uid = period === "daily" ? data.user_id : doc.id;
  const score = data[period === "daily" ? "score" : `${period}_score`];
  if (!isPlayer(uid) || !Number.isSafeInteger(score)) return [];
  const row: Score = { user_id: uid, score };
  if (period === "daily" && Number.isSafeInteger(data.daily_rank) && data.daily_rank > 0) {
    row.daily_rank = data.daily_rank;
  }
  return [row];
}

async function friendScores(
  tx: Transaction, viewer: string, period: Period, question: string | null, limit: number,
) {
  const { rows: friends, next } = await relationships(tx, viewer, true);
  const profiles = await visibleProfiles(tx, viewer, [viewer, ...friends.map((f) => f.friend_user_id)]);
  if (!profiles.has(viewer)) return { entries: [] };

  // Use equality filters and direct aggregate lookups so ordering friends by
  // score doesn't require an extra Firestore composite index.
  const ids = [...profiles.keys()];
  const rows: { row: Score; submittedAt: number }[] = [];
  for (let i = 0; i < ids.length; i += FIRESTORE_IN_CAP) {
    const chunk = ids.slice(i, i + FIRESTORE_IN_CAP);
    const docs = period === "daily"
      ? (await tx.get(adminFirestore.collection("leaderboard_entries")
        .where("question_id", "==", question).where("user_id", "in", chunk))).docs
      : await tx.getAll(...chunk.map((id) => adminFirestore.collection("user_aggregates").doc(id)));
    for (const doc of docs) {
      const [row] = readScore(doc, period);
      if (row) rows.push({ row, submittedAt: doc.data()?.submitted_at?.toMillis?.() ?? Number.MAX_SAFE_INTEGER });
    }
  }
  // A reveal can briefly expose scores before its rank writer has finished.
  rows.sort((a, b) => b.row.score - a.row.score
    || (a.row.daily_rank && b.row.daily_rank ? a.row.daily_rank - b.row.daily_rank : 0)
    || a.submittedAt - b.submittedAt);
  const seen = new Set<string>();
  const entries = rows.flatMap(({ row }) => {
    const profile = profiles.get(row.user_id);
    if (!profile || seen.has(row.user_id)) return [];
    seen.add(row.user_id);
    return [{ ...row, ...profile }];
  }).slice(0, limit);
  return { entries, ...(next && { partial: true }) };
}

async function globalScores(
  tx: Transaction, viewer: string | null, period: Period, question: string | null, limit: number,
) {
  const query = period === "daily"
    ? adminFirestore.collection("leaderboard_entries").where("question_id", "==", question)
      .orderBy("score", "desc").orderBy("submitted_at", "asc")
    : adminFirestore.collection("user_aggregates").orderBy(`${period}_score`, "desc");
  const entries = [];
  const seen = new Set<string>();
  let scanned = 0;
  let pageSize = limit;
  let page = await tx.get(query.limit(pageSize));
  while (!page.empty) {
    const previousCount = entries.length;
    const rows = page.docs.flatMap((doc) => readScore(doc, period));
    const profiles = await visibleProfiles(tx, viewer, rows.map((row) => row.user_id));
    for (const row of rows) {
      const profile = profiles.get(row.user_id);
      if (!profile || seen.has(row.user_id)) continue;
      seen.add(row.user_id);
      entries.push({ ...row, ...profile });
      if (entries.length === limit) return { entries };
    }
    scanned += page.size;
    if (scanned >= MAX_LIMIT || page.size < pageSize) break;
    // Hidden or seeded rows shouldn't force a separate round trip per player.
    const next = entries.length === previousCount ? pageSize * 2 : limit - entries.length;
    pageSize = Math.min(next, MAX_LIMIT - scanned);
    page = await tx.get(query.startAfter(page.docs[page.size - 1]).limit(pageSize));
  }
  // A full scan window can consist entirely of private or blocked players.
  return { entries, ...(scanned >= MAX_LIMIT && { partial: true }) };
}

export async function GET(req: Request) {
  const params = new URL(req.url).searchParams;
  const period = params.get("period") ?? "daily";
  const scope = params.get("scope") ?? "global";
  if ((period !== "daily" && period !== "weekly" && period !== "alltime")
      || (scope !== "global" && scope !== "friends")) {
    return socialJSON({ error: "invalid request" }, 400);
  }
  const limit = Math.min(MAX_LIMIT, Math.max(1, parseInt(params.get("limit") ?? "", 10) || MAX_LIMIT));
  const viewer = (await requireAuth(req, true))?.uid ?? null;
  if ((scope === "friends" || req.headers.has("authorization")) && !isPlayer(viewer)) {
    return socialJSON({ error: "unauthorized" }, 401);
  }

  const blocked = await limitSocial(req, "leaderboard", viewer);
  if (blocked) return blocked;
  const result = await adminFirestore.runTransaction(async (tx) => {
    const question = period === "daily" ? await latestQuestion(tx) : null;
    if (period === "daily" && !question) return { entries: [] };
    return scope === "friends" && viewer
      ? friendScores(tx, viewer, period, question, limit)
      : globalScores(tx, viewer, period, question, limit);
  }, { readOnly: true });

  return socialJSON(result);
}
