import { createHash } from "node:crypto";
import { FieldPath, type Transaction } from "firebase-admin/firestore";
import { NextResponse } from "next/server";
import { adminFirestore } from "@/lib/firebase";
import { displayHandle, optedIn } from "@/lib/auth";
import { hashDeviceToken, hashIp } from "@/lib/hash";
import { getRateLimiter, getDailyRateLimiter } from "@/lib/ratelimit";

export function socialJSON(body: unknown, status = 200) {
  return NextResponse.json(body, {
    status,
    headers: { "Cache-Control": "private, no-store", Vary: "Authorization" },
  });
}

/** Independent scopes keep browsing or registration separate from voting and moderation. */
export async function limitSocial(req: Request, scope: string, uid: string | null) {
  const subject = uid ? "user:" + hashDeviceToken(uid) : "ip:" + hashIp(req);
  const key = `social:${scope}:${subject}`;
  let result = await getRateLimiter().check(key);
  if (result.ok && req.method === "POST") result = await getDailyRateLimiter().check(key);
  if (result.ok) return null;
  const response = socialJSON({ error: "rate limit exceeded" }, 429);
  response.headers.set("Retry-After", String(Math.max(1, Math.ceil(result.retryAfterMs / 1000))));
  return response;
}

export function unavailable() {
  return socialJSON({ error: "not found" }, 404);
}

export function isSegment(id: string) {
  return id.length > 0 && id.length <= 128 && id === id.trim()
    && !id.includes("/") && id !== "." && id !== ".." && !/^__.*__$/.test(id);
}

export function isPlayer(id: unknown): id is string {
  return typeof id === "string" && isSegment(id) && !/^demo-/i.test(id);
}

export function blockRef(owner: string, target: string) {
  return adminFirestore.collection("users").doc(owner).collection("blocked").doc(target);
}

// Read profiles and both block directions from the same snapshot as the friendship
// or scores. Never serialize complete profile documents into social responses.
export async function visibleProfiles(tx: Transaction, viewer: string | null, ids: string[]) {
  const profiles = new Map<string, { handle: string | null; locale: string }>();
  const users = adminFirestore.collection("users");
  const players = Array.from(new Set(ids.filter(isPlayer)));
  if (!players.length) return profiles;
  const refs = players.flatMap((id) => {
    const profile = users.doc(id);
    return viewer && viewer !== id
      ? [profile, blockRef(viewer, id), blockRef(id, viewer)]
      : [profile];
  });
  const snapshots = await tx.getAll(...refs);
  let index = 0;
  for (const id of players) {
    const profile = snapshots[index++].data();
    const [outgoing, incoming] = viewer && viewer !== id
      ? [snapshots[index++], snapshots[index++]] : [];
    if (!profile || !optedIn(profile) || profile.shadowbanned || profile.disabled ||
        profile.deleted_at || profile.deletion_pending || outgoing?.exists || incoming?.exists) continue;
    profiles.set(id, {
      handle: displayHandle(id, profile),
      locale: typeof profile.locale === "string" ? profile.locale : "en",
    });
  }
  return profiles;
}

// Keep the existing unordered pair key so simultaneous requests share one write
// lock. A new opaque revision prevents an old approval or delete from applying
// to a later request. Existing documents retain their unsuffixed IDs.
export function pairRef(a: string, b: string) {
  const key = createHash("sha1").update([a, b].sort().join(":")).digest("hex");
  return adminFirestore.collection("friendships").doc(key);
}

export function friendshipID(id: string, revision: string | undefined) {
  return revision ? `${id}~${revision}` : id;
}

export async function currentFriendship(tx: Transaction, id: string) {
  if (!isSegment(id)) return null;
  const key = id.match(/^([a-f0-9]{40})~[a-f0-9]{32}$/)?.[1] ?? id;
  const ref = adminFirestore.collection("friendships").doc(key);
  const data = (await tx.get(ref)).data();
  return data && friendshipID(key, data.request_revision) === id ? { ref, data } : null;
}

// Block and request must also account for legacy documents with noncanonical IDs.
export async function pairRelationships(tx: Transaction, a: string, b: string) {
  const collection = adminFirestore.collection("friendships");
  const read = (from: string, to: string) => tx.get(collection
    .where("requester_id", "==", from).where("accepter_id", "==", to));
  const [outgoing, incoming] = await Promise.all([read(a, b), read(b, a)]);
  return [...outgoing.docs, ...incoming.docs];
}

const PAGE_SIZE = 100;
type FriendsCursor = [string | null, string | null];

export function friendsCursor(raw: string | null): FriendsCursor | null {
  if (raw === null) return ["", ""];
  if (!raw.length || raw.length > 2048) return null;
  try {
    const bytes = Buffer.from(raw, "base64url");
    if (bytes.toString("base64url") !== raw) return null;
    const parsed: unknown = JSON.parse(bytes.toString());
    if (!Array.isArray(parsed) || parsed.length !== 2 ||
        !parsed.every((v) => v === null || (typeof v === "string" && isSegment(v)))) return null;
    return [parsed[0], parsed[1]];
  } catch {
    return null;
  }
}

export async function relationships(
  tx: Transaction, viewer: string, acceptedOnly = false, cursor: FriendsCursor = ["", ""],
) {
  const collection = adminFirestore.collection("friendships");
  const read = async (field: string, after: string | null) => {
    if (after === null) return { docs: [], next: null };
    let query = collection.where(field, "==", viewer);
    if (acceptedOnly) query = query.where("status", "==", "accepted");
    query = query.orderBy(FieldPath.documentId()).limit(PAGE_SIZE + 1);
    if (after) query = query.startAfter(after);
    const page = await tx.get(query);
    const docs = page.docs.slice(0, PAGE_SIZE);
    return { docs, next: page.size > PAGE_SIZE ? docs[PAGE_SIZE - 1].id : null };
  };
  const [outgoing, incoming] = await Promise.all([
    read("requester_id", cursor[0]), read("accepter_id", cursor[1]),
  ]);
  const rows = [...outgoing.docs, ...incoming.docs].flatMap((doc) => {
    const data = doc.data();
    if (data.status !== "accepted" && (acceptedOnly || data.status !== "pending")) return [];
    const sent = data.requester_id === viewer;
    const other = sent ? data.accepter_id : data.requester_id;
    if (!isPlayer(other) || other === viewer) return [];
    return [{
      id: friendshipID(doc.id, data.request_revision),
      friend_user_id: other,
      status: data.status,
      direction: sent ? "outgoing" : "incoming",
    }];
  });
  const next = outgoing.next || incoming.next
    ? Buffer.from(JSON.stringify([outgoing.next, incoming.next])).toString("base64url") : null;
  return { rows, next };
}
