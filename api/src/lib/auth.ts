import { createHash } from "node:crypto";
import { FieldValue, type DocumentData, type DocumentReference, type Transaction } from "firebase-admin/firestore";
import { adminAuth, adminFirestore } from "@/lib/firebase";
import type { DecodedIdToken } from "firebase-admin/auth";

export async function requireAuth(req: Request, checkRevoked = false): Promise<DecodedIdToken | null> {
  const header = req.headers.get("authorization") ?? req.headers.get("Authorization");
  if (!header) return null;
  const match = /^Bearer\s+(.+)$/i.exec(header);
  if (!match) return null;
  const token = match[1].trim();
  if (!token) return null;
  try {
    return await adminAuth.verifyIdToken(token, checkRevoked);
  } catch {
    return null;
  }
}

export interface UserProfile {
  uid: string;
  handle: string | null;
  is_public: boolean;
  locale: string;
  shadowbanned: boolean;
}

// Older app versions created public profiles automatically. Only an explicit
// preference with this version counts as permission to show a player.
const PUBLIC_PROFILE_VERSION = 1;

export function optedIn(data?: DocumentData) {
  return data?.is_public === true && data.public_profile_version === PUBLIC_PROFILE_VERSION;
}

export function displayHandle(uid: string, data?: DocumentData) {
  if (typeof data?.handle === "string" && data.handle.trim()) return data.handle.trim();
  if (!optedIn(data)) return null;
  const tag = createHash("sha256").update("relatably-player:" + uid).digest("hex").slice(0, 6);
  return "Player " + tag.toUpperCase();
}

function userProfile(uid: string, locale: string, data?: DocumentData): UserProfile {
  return {
    uid,
    handle: displayHandle(uid, data),
    is_public: optedIn(data),
    locale: typeof data?.locale === "string" ? data.locale : locale,
    shadowbanned: data?.shadowbanned === true,
  };
}

function unavailable(data?: DocumentData) {
  return data?.deletion_pending || data?.deleted_at || data?.disabled;
}

export async function getUserProfile(uid: string): Promise<UserProfile | null> {
  const snapshot = await adminFirestore.collection("users").doc(uid).get();
  const data = snapshot.data();
  return unavailable(data) ? null : userProfile(uid, "en", data);
}

export async function writableAccount(tx: Transaction, uid: string, firestore = adminFirestore) {
  const snapshot = await tx.get(firestore.collection("users").doc(uid));
  if (unavailable(snapshot.data())) return null;
  if (!snapshot.exists) {
    // Deletion may have completed after token verification. A fresh identity
    // check under this document lock closes the profile recreation race.
    try {
      if ((await adminAuth.getUser(uid)).disabled) return null;
    } catch (error) {
      if ((error as { code?: string })?.code === "auth/user-not-found") return null;
      throw error;
    }
  }
  return snapshot;
}

export async function getOrCreateUserDoc(uid: string, locale: string, visibility?: boolean) {
  return adminFirestore.runTransaction(async (tx) => {
    const snapshot = await writableAccount(tx, uid);
    if (!snapshot) return null;
    const existing = snapshot.data();
    const preference = {
      is_public: visibility === true,
      public_profile_version: visibility ? PUBLIC_PROFILE_VERSION : null,
    };
    if (!snapshot.exists) {
      tx.set(snapshot.ref, {
        handle: null,
        ...preference,
        locale,
        shadowbanned: false,
        created_at: FieldValue.serverTimestamp(),
      });
    } else if (visibility !== undefined &&
        (visibility !== existing?.is_public || preference.public_profile_version !== existing?.public_profile_version)) {
      tx.update(snapshot.ref, preference);
    }
    return userProfile(uid, locale, visibility === undefined ? existing : { ...existing, ...preference });
  });
}

/** Share and report writes must serialize with the same profile marker as account deletion. */
export function writeAccountEvent(uid: string, ref: DocumentReference, data: DocumentData) {
  return adminFirestore.runTransaction(async (tx) => {
    if (!await writableAccount(tx, uid)) return false;
    tx.set(ref, data);
    return true;
  });
}
