import { NextResponse } from "next/server";
import { archiveBoundary, rankedAnswers, revealedPage } from "@/lib/revealedRounds";

export const dynamic = "force-dynamic";

const DEFAULT_LIMIT = 20;
const MAX_LIMIT = 50;
const THUMBNAIL_CLUSTERS = 5;

export async function GET(req: Request) {
  const url = new URL(req.url);
  const cursorRaw = url.searchParams.get("cursor");
  const limitRaw = url.searchParams.get("limit");

  let limit = DEFAULT_LIMIT;
  if (limitRaw) {
    const parsed = Number.parseInt(limitRaw, 10);
    if (Number.isFinite(parsed) && parsed > 0) {
      limit = Math.min(parsed, MAX_LIMIT);
    }
  }

  const after = cursorRaw === null ? undefined : archiveBoundary(cursorRaw);
  if (after === null) return NextResponse.json({ error: "invalid cursor" }, { status: 400 });
  const { rounds, next } = await revealedPage(limit, after);

  const tiles = await Promise.all(
    rounds.map(async (round) => {
      const ranked = await rankedAnswers(round.id, THUMBNAIL_CLUSTERS);
      const winner = ranked.find((cluster) => cluster.final_rank === 1);
      return {
        question_id: round.id,
        question_text: round.text,
        verdict_text: winner?.canonical_text ?? "",
        top_clusters: ranked.map((cluster) => cluster.canonical_text),
        created_at: round.playedAt.toDate().toISOString(),
      };
    }),
  );

  return NextResponse.json({ tiles, next_cursor: next });
}
