import { z } from "zod";
import { FieldValue } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { currentFriendship, isPlayer, limitSocial, socialJSON, unavailable, visibleProfiles } from "@/lib/social";

const Schema = z.object({ friendship_id: z.string().min(1) });

export async function POST(req: Request) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "friend-accept", decoded.uid);
  if (limited) return limited;
  const parsed = Schema.safeParse(await req.json().catch(() => null));
  if (!parsed.success) return socialJSON({ error: "invalid request" }, 400);

  const id = parsed.data.friendship_id;
  const accepted = await adminFirestore.runTransaction(async (tx) => {
    const current = await currentFriendship(tx, id);
    if (!current || current.data.accepter_id !== decoded.uid) return false;
    const { requester_id: requester, status } = current.data;
    if (!isPlayer(requester) || requester === decoded.uid) return false;
    const visible = await visibleProfiles(tx, decoded.uid, [decoded.uid, requester]);
    if (visible.size !== 2) return false;
    if (status === "accepted") return true;
    if (status !== "pending") return false;
    tx.update(current.ref, { status: "accepted", accepted_at: FieldValue.serverTimestamp() });
    return true;
  });
  return accepted ? socialJSON({ id, status: "accepted" }) : unavailable();
}
