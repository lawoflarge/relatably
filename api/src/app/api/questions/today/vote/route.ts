import { NextResponse } from "next/server";
import { requireAuth } from "@/lib/auth";
import { adminFirestore } from "@/lib/firebase";
import { hashDeviceToken } from "@/lib/hash";
import { hasVotes, isCounted, ownsVote } from "@/lib/votes";

export const dynamic = "force-dynamic";

const headers = { "Cache-Control": "private, no-store", Vary: "Authorization, X-Device-Token" };
const documentId = /^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,255}$/;

function failure(error: string, status: number) {
  return NextResponse.json({ error }, { status, headers });
}

export async function GET(req: Request) {
  const params = new URL(req.url).searchParams;
  const questionId = params.get("question_id");
  const token = req.headers.get("X-Device-Token");
  if (params.size !== 1 || !questionId || !documentId.test(questionId)
    || (token !== null && (!token || token.length > 256))) {
    return failure("invalid request", 400);
  }

  const userId = (await requireAuth(req, true))?.uid ?? null;
  if (!userId && (req.headers.has("authorization") || !token)) {
    return failure("unauthorized", 401);
  }
  const deviceHash = token ? hashDeviceToken(token) : null;

  try {
    const question = await adminFirestore.collection("questions").doc(questionId).get();
    if (question.data()?.status !== "live") return failure("question closed", 409);

    // Anchor the read-only snapshot to the live question read. A concurrent
    // withdrawal or reveal cannot mix two different states of the round.
    const vote = await adminFirestore.runTransaction(async (tx) => {
      const submissions = adminFirestore.collection("submissions").where("question_id", "==", questionId);
      async function findOwn(field: "user_id" | "device_user_id", value: string) {
        const rows = await tx.get(submissions.where(field, "==", value).select(
          "user_id", "device_user_id", "moderation_status", "deleted_by_user_at", "normalized_cluster_id",
        ));
        return rows.docs.find((doc) => {
          const row = doc.data();
          return isCounted(row.moderation_status) && ownsVote(row, userId, deviceHash);
        });
      }

      let own = userId ? await findOwn("user_id", userId) : undefined;
      if (!own && deviceHash) own = await findOwn("device_user_id", deviceHash);
      const clusterId = own?.data().normalized_cluster_id;
      if (!own || typeof clusterId !== "string" || !documentId.test(clusterId)) return null;

      const cluster = (await tx.get(adminFirestore.collection("answer_clusters").doc(clusterId))).data();
      if (cluster?.question_id !== questionId || !hasVotes(cluster.submission_count)) return null;
      return { submission_id: own.id, cluster_id: clusterId };
    }, { readOnly: true, readTime: question.readTime });

    return NextResponse.json({
      question_id: questionId,
      submission_id: vote?.submission_id ?? null,
      cluster_id: vote?.cluster_id ?? null,
    }, { headers });
  } catch {
    // Clients preserve their local copy unless the server confirms absence.
    return failure("vote lookup unavailable", 503);
  }
}
