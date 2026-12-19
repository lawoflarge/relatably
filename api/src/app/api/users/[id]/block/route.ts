import { FieldValue } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth, writableAccount } from "@/lib/auth";
import { blockRef, isPlayer, limitSocial, pairRef, pairRelationships, socialJSON, unavailable } from "@/lib/social";

export const dynamic = "force-dynamic";
type Context = { params: Promise<{ id: string }> };

export function POST(req: Request, ctx: Context) {
  return setBlock(req, ctx, true);
}

export function DELETE(req: Request, ctx: Context) {
  return setBlock(req, ctx, false);
}

async function setBlock(req: Request, ctx: Context, enabled: boolean) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "block", decoded.uid);
  if (limited) return limited;
  const me = decoded.uid;
  const { id: them } = await ctx.params;
  if (me === them) return socialJSON({ error: "invalid request" }, 400);
  if (!isPlayer(them)) return unavailable();

  // Allow a block even after the profile goes private. Don't disclose whether
  // the user exists or has already blocked the caller.
  const ok = await adminFirestore.runTransaction(async (tx) => {
    if (!await writableAccount(tx, me)) return false;
    const ref = blockRef(me, them);
    const blocked = await tx.get(ref);
    if (!enabled && !blocked.exists) return true;

    // Lock the canonical slot even if an incoming request hasn't committed yet.
    await tx.get(pairRef(me, them));
    const friendships = await pairRelationships(tx, me, them);
    if (!enabled) tx.delete(ref);
    else if (!blocked.exists) tx.set(ref, { created_at: FieldValue.serverTimestamp() });
    // Unblocking must not revive an old friendship from before block filtering.
    for (const friendship of friendships) tx.delete(friendship.ref);
    return true;
  });
  return ok ? socialJSON({ ok: true }) : unavailable();
}
