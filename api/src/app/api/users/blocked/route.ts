import { FieldPath } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { isPlayer, limitSocial, isSegment, socialJSON } from "@/lib/social";

export const dynamic = "force-dynamic";

const PAGE_SIZE = 100;

export async function GET(req: Request) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "blocked-list", decoded.uid);
  if (limited) return limited;

  let query = adminFirestore.collection("users").doc(decoded.uid).collection("blocked")
    .orderBy(FieldPath.documentId()).limit(PAGE_SIZE + 1);
  const cursor = req.headers.get("X-Blocked-After");
  if (cursor !== null) {
    const id = Buffer.from(cursor, "base64url").toString();
    if (!isSegment(id) || Buffer.from(id).toString("base64url") !== cursor) {
      return socialJSON({ error: "invalid cursor" }, 400);
    }
    query = query.startAfter(id);
  }

  const page = await query.get();
  const rows = page.docs.slice(0, PAGE_SIZE);
  const blocked = rows.filter((doc) => isPlayer(doc.id)).map((doc) => {
    const time = doc.data().created_at?.toMillis?.();
    return { user_id: doc.id, handle: null, blocked_at: Number.isSafeInteger(time) && time > 0 ? time : 0 };
  });
  const next = page.size > PAGE_SIZE ? Buffer.from(rows[rows.length - 1].id).toString("base64url") : null;
  return socialJSON({ blocked, next_cursor: next });
}
