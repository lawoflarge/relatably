import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { friendsCursor, isPlayer, limitSocial, relationships, socialJSON, visibleProfiles } from "@/lib/social";

export const dynamic = "force-dynamic";

export async function GET(req: Request) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const me = decoded.uid;
  const cursor = friendsCursor(req.headers.get("X-Friends-After"));
  if (!cursor) return socialJSON({ error: "invalid cursor" }, 400);
  const blocked = await limitSocial(req, "friends", me);
  if (blocked) return blocked;
  const page = await adminFirestore.runTransaction(async (tx) => {
    const { rows: candidates, next } = await relationships(tx, me, false, cursor);
    const profiles = await visibleProfiles(tx, me, [me, ...candidates.map((row) => row.friend_user_id)]);
    if (!profiles.has(me)) return { friendships: [], next_cursor: null };
    const friendships = candidates.flatMap((row) => {
      const profile = profiles.get(row.friend_user_id);
      return profile ? [{ ...row, ...profile }] : [];
    });
    return { friendships, next_cursor: next };
  }, { readOnly: true });

  return socialJSON(page);
}
