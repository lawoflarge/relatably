import { FieldValue, type Query } from "firebase-admin/firestore";
import { adminAuth, adminFirestore } from "@/lib/firebase";
import { requireAuth } from "@/lib/auth";
import { isPlayer, socialJSON } from "@/lib/social";

export const dynamic = "force-dynamic";

const PAGE_SIZE = 300;

function alreadyDeleted(error: unknown) {
  return (error as { code?: string })?.code === "auth/user-not-found";
}

// Every update clears the field used by the query. A retry therefore picks up
// only remaining rows. Transactional reads protect a shared device that has
// since been linked to another account.
async function erase(query: Query, redact?: Record<string, unknown>) {
  while (true) {
    const count = await adminFirestore.runTransaction(async (tx) => {
      const page = await tx.get(query.limit(PAGE_SIZE));
      for (const doc of page.docs) {
        if (redact) tx.update(doc.ref, redact);
        else tx.delete(doc.ref);
      }
      return page.size;
    });
    if (count < PAGE_SIZE) return;
  }
}

export async function POST(req: Request) {
  const decoded = await requireAuth(req);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const uid = decoded.uid;
  const profile = adminFirestore.collection("users").doc(uid);

  try {
    if ((await requireAuth(req, true))?.uid !== uid) {
      // Only a signed token for an already deleted identity may finish an
      // interrupted final marker removal. A revoked token cannot start deletion.
      if ((await profile.get()).data()?.deletion_pending === true) {
        try {
          await adminAuth.getUser(uid);
        } catch (error) {
          if (!alreadyDeleted(error)) throw error;
          await profile.delete();
          return socialJSON({ ok: true });
        }
      }
      return socialJSON({ error: "unauthorized" }, 401);
    }

    // Hide the account first and prevent registration or new social writes
    // during cleanup. Failure leaves a private, retryable marker only.
    await profile.set({ is_public: false, deletion_pending: true });
    const owned = (name: string, field = "user_id") =>
      adminFirestore.collection(name).where(field, "==", uid);

    await erase(owned("submissions"), {
      user_id: null,
      device_user_id: null,
      attempt_binding: FieldValue.delete(),
      ip_hash: null,
      raw_text: "[deleted]",
      deleted_by_user_at: FieldValue.serverTimestamp(),
    });
    await erase(owned("device_users", "linked_user_id"), {
      linked_user_id: null,
      device_token: FieldValue.delete(),
    });
    await erase(owned("content_reports", "reporter_user_id"), {
      reporter_user_id: null,
      reporter_device_user_id: null,
      reporter_ip_hash: null,
    });
    await erase(owned("leaderboard_entries"));
    await erase(owned("share_events"));
    await erase(owned("friendships", "requester_id"));
    await erase(owned("friendships", "accepter_id"));
    await erase(profile.collection("blocked"));
    await adminFirestore.collection("user_aggregates").doc(uid).delete();

    try {
      await adminAuth.deleteUser(uid);
    } catch (error) {
      if (!alreadyDeleted(error)) throw error;
    }
    await profile.delete();
    return socialJSON({ ok: true });
  } catch {
    return socialJSON({ error: "account deletion incomplete" }, 503);
  }
}
