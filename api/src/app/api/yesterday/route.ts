import { NextResponse } from "next/server";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { rankedAnswers, revealedPage } from "@/lib/revealedRounds";
import { hashDeviceToken } from "@/lib/hash";
import { isCounted, ownsVote } from "@/lib/votes";

export const dynamic = "force-dynamic";

const TOP_N = 10;

export async function GET(req: Request) {
  const url = new URL(req.url);
  // Keep the query fallback until older clients have upgraded.
  const deviceToken = req.headers.get("X-Device-Token") ?? url.searchParams.get("device_token");
  const headers = { "Cache-Control": "private, no-store", Vary: "Authorization, X-Device-Token" };
  const decoded = await requireAuth(req, true);
  if (!decoded && req.headers.has("authorization")) {
    return NextResponse.json({ error: "unauthorized" }, { status: 401, headers });
  }
  const userId = decoded?.uid ?? null;
  const deviceHash = deviceToken ? hashDeviceToken(deviceToken) : null;

  const { rounds: [round] } = await revealedPage(1);
  if (!round) {
    return NextResponse.json({ error: "no revealed question yet" }, { status: 404, headers });
  }

  const top_clusters = await rankedAnswers(round.id, TOP_N);

  let self_cluster_id: string | null = null;
  if (userId || deviceHash) {
    const submissions = adminFirestore.collection("submissions").where("question_id", "==", round.id);
    async function findOwn(field: "user_id" | "device_user_id", value: string) {
      const result = await submissions.where(field, "==", value).get();
      return result.docs.find((doc) => {
        const vote = doc.data();
        return isCounted(vote.moderation_status) && ownsVote(vote, userId, deviceHash);
      });
    }
    let own = userId ? await findOwn("user_id", userId) : undefined;
    if (!own && deviceHash) own = await findOwn("device_user_id", deviceHash);
    self_cluster_id = own?.data().normalized_cluster_id ?? null;
  }

  return NextResponse.json({
    id: round.id,
    text: round.text,
    top_clusters,
    self_cluster_id,
  }, { headers });
}
