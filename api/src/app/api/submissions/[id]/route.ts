import { NextResponse } from "next/server";
import { z } from "zod";
import { hasVotes, isCounted, ownsVote } from "@/lib/votes";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth, writableAccount } from "@/lib/auth";
import { hashDeviceToken } from "@/lib/hash";

export const dynamic = "force-dynamic";

const DeleteSchema = z.object({
  device_token: z.string().min(1).max(256).optional(),
});

/**
 * Lets a user immediately remove their own submission from the live
 * wordcloud, as required by App Review Guideline 1.2.
 *
 * Ownership is proven either by a Firebase ID token (Sign in with Apple users)
 * or by a matching device_token hash (anonymous users). The submission row is
 * deleted and the parent cluster's submission_count is decremented so the
 * wordcloud reflects the removal in real time.
 */
export async function DELETE(
  req: Request,
  ctx: { params: Promise<{ id: string }> },
) {
  const { id } = await ctx.params;
  if (!id || id.includes("/")) {
    return NextResponse.json({ error: "not found" }, { status: 404 });
  }

  const ref = adminFirestore.collection("submissions").doc(id);
  let body: z.infer<typeof DeleteSchema> = {};
  try {
    const json = await req.json().catch(() => ({}));
    body = DeleteSchema.parse(json);
  } catch {
    return NextResponse.json({ error: "invalid request" }, { status: 400 });
  }

  const decoded = await requireAuth(req, true);
  if (!decoded && req.headers.has("authorization")) {
    return NextResponse.json({ error: "unauthorized" }, { status: 401 });
  }
  const userId = decoded?.uid ?? null;
  const deviceUserId = body.device_token
    ? hashDeviceToken(body.device_token)
    : null;

  const result = await adminFirestore.runTransaction(async (tx) => {
    if (userId && !await writableAccount(tx, userId)) return "inactive";
    const snap = await tx.get(ref);
    if (!snap.exists) return "missing";
    const data = snap.data()!;
    if (!ownsVote(data, userId, deviceUserId)) return "forbidden";

    // Complete all reads before writing. A concurrent delete must not
    // decrement another person's vote when Firestore retries this callback.
    const clusterId = data.normalized_cluster_id;
    if (clusterId && isCounted(data.moderation_status)) {
      const clusterRef = adminFirestore.doc(`answer_clusters/${clusterId}`);
      const cluster = await tx.get(clusterRef);
      const count = cluster.data()?.submission_count;
      if (count === 1) {
        tx.delete(clusterRef);
      } else if (hasVotes(count)) {
        tx.update(clusterRef, { submission_count: count - 1 });
      }
    }
    tx.delete(ref);
    return "deleted";
  });

  if (result === "inactive") return NextResponse.json({ error: "unauthorized" }, { status: 401 });
  if (result === "missing") return NextResponse.json({ error: "not found" }, { status: 404 });
  if (result === "forbidden") return NextResponse.json({ error: "forbidden" }, { status: 403 });
  return NextResponse.json({ ok: true });
}
