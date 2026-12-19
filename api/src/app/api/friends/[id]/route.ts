import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { currentFriendship, isPlayer, limitSocial, socialJSON, unavailable } from "@/lib/social";

export async function DELETE(
  req: Request,
  ctx: { params: Promise<{ id: string }> },
) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "friend-remove", decoded.uid);
  if (limited) return limited;
  const { id } = await ctx.params;
  const removed = await adminFirestore.runTransaction(async (tx) => {
    const current = await currentFriendship(tx, id);
    if (!current || (current.data.requester_id !== decoded.uid &&
        current.data.accepter_id !== decoded.uid)) return false;
    tx.delete(current.ref);
    return true;
  });
  return removed ? socialJSON({ ok: true }) : unavailable();
}
