import { NextResponse } from "next/server";
import { isQuestionId, rankedAnswers, revealedRound } from "@/lib/revealedRounds";
import { adminFirestore } from "@/lib/firebase";

export const dynamic = "force-dynamic";

const DEFAULT_LIMIT = 50;
const MAX_LIMIT = 200;

export async function GET(
  req: Request,
  ctx: { params: Promise<{ id: string }> },
) {
  const { id } = await ctx.params;
  if (!isQuestionId(id) || /^demo-/i.test(id)) {
    return NextResponse.json({ error: "not found" }, { status: 404 });
  }
  const url = new URL(req.url);
  const limitRaw = url.searchParams.get("limit");

  let limit = DEFAULT_LIMIT;
  if (limitRaw) {
    const parsed = Number.parseInt(limitRaw, 10);
    if (Number.isFinite(parsed) && parsed > 0) {
      limit = Math.min(parsed, MAX_LIMIT);
    }
  }

  const ref = adminFirestore.collection("questions").doc(id);
  const snap = await ref.get();
  const round = snap.exists ? revealedRound(id, snap.data()) : null;
  if (!round) {
    return NextResponse.json({ error: "not found" }, { status: 404 });
  }

  return NextResponse.json({
    id,
    text: round.text,
    created_at: round.playedAt.toDate().toISOString(),
    top_clusters: await rankedAnswers(id, limit),
  });
}
