import { randomBytes } from "node:crypto";
import { z } from "zod";
import { FieldValue } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import {
  friendshipID, isPlayer, limitSocial, pairRef, pairRelationships, socialJSON, unavailable, visibleProfiles,
} from "@/lib/social";

const Schema = z.object({ target_user_id: z.string().min(1) });

export async function POST(req: Request) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "friend-request", decoded.uid);
  if (limited) return limited;
  const parsed = Schema.safeParse(await req.json().catch(() => null));
  if (!parsed.success) return socialJSON({ error: "invalid request" }, 400);

  const me = decoded.uid;
  const target = parsed.data.target_user_id;
  if (target === me) return socialJSON({ error: "cannot friend yourself" }, 400);
  if (!isPlayer(target)) return unavailable();

  const ref = pairRef(me, target);
  const revision = randomBytes(16).toString("hex");
  const result = await adminFirestore.runTransaction(async (tx) => {
    const visible = await visibleProfiles(tx, me, [me, target]);
    if (visible.size !== 2) return null;

    const current = await tx.get(ref);
    const existing = current.exists ? current : (await pairRelationships(tx, me, target))[0];
    if (existing) {
      const row = existing.data();
      if (!row || !((row.requester_id === me && row.accepter_id === target)
          || (row.requester_id === target && row.accepter_id === me))
          || (row.status !== "pending" && row.status !== "accepted")) return null;
      return { id: friendshipID(existing.id, row.request_revision), status: row.status };
    }

    tx.set(ref, {
      requester_id: me,
      accepter_id: target,
      request_revision: revision,
      status: "pending",
      created_at: FieldValue.serverTimestamp(),
    });
    return { id: friendshipID(ref.id, revision), status: "pending" };
  });
  return result ? socialJSON(result) : unavailable();
}
