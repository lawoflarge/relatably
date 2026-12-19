import { createHash, randomUUID } from "node:crypto";
import { NextResponse } from "next/server";
import { z } from "zod";
import { FieldValue } from "firebase-admin/firestore";
import { adminFirestore } from "@/lib/firebase";
import { normalize, clusterId } from "@/lib/normalize";
import { containsProfanity } from "@/lib/profanity";
import { hashIp, hashDeviceToken } from "@/lib/hash";
import { requireAuth, writableAccount } from "@/lib/auth";
import { getRateLimiter } from "@/lib/ratelimit";
import { reviewSubmission } from "@/lib/moderationReview";
import { hasVotes, isCounted, ownsVote } from "@/lib/votes";

const SubmitSchema = z.object({
  question_id: z.string().min(1).max(256).refine((id) => !id.includes("/")),
  device_token: z.string().min(1).max(256),
  submission_nonce: z.uuid().optional(),
  raw_text: z.string().min(1).max(280),
  dwell_ms: z.number().int().nonnegative(),
});

type AcceptedAttempt = { hash: string; binding: string };

const MIN_DWELL_MS = 3000;

function minuteOfDay(d: Date): number {
  return d.getUTCHours() * 60 + d.getUTCMinutes();
}

export async function POST(req: Request) {
  let parsed;
  try {
    parsed = SubmitSchema.parse(await req.json());
  } catch {
    return NextResponse.json({ error: "invalid request" }, { status: 400 });
  }

  if (parsed.dwell_ms < MIN_DWELL_MS) {
    return NextResponse.json({ error: "dwell too short" }, { status: 400 });
  }

  const normalizedText = normalize(parsed.raw_text);
  if (containsProfanity(parsed.raw_text) || containsProfanity(normalizedText)) {
    return NextResponse.json(
      { error: "that won't fly. try again." },
      { status: 400 },
    );
  }

  if (!normalizedText) {
    return NextResponse.json(
      { error: "empty after normalization" },
      { status: 400 },
    );
  }

  const ipHash = hashIp(req);

  const rl = await getRateLimiter().check(ipHash);
  if (!rl.ok) {
    return NextResponse.json(
      { error: "rate limit exceeded" },
      { status: 429, headers: { "retry-after": String(Math.ceil(rl.retryAfterMs / 1000)) } },
    );
  }

  const decoded = await requireAuth(req, true);
  if (!decoded && req.headers.has("authorization")) {
    return NextResponse.json({ error: "unauthorized" }, { status: 401 });
  }
  const userId = decoded?.uid ?? null;

  // Do not publish even briefly before the configured checks have succeeded.
  // External moderation must also stay outside Firestore's retryable callback.
  let verdict;
  try {
    verdict = await reviewSubmission({ raw_text: parsed.raw_text });
  } catch {
    return NextResponse.json({ error: "review unavailable. try again." }, { status: 503 });
  }
  if (verdict.verdict !== "pass") {
    return NextResponse.json({ error: "that won't fly. try again." }, { status: 400 });
  }

  const questionId = parsed.question_id;
  const cId = clusterId(questionId, normalizedText);
  const deviceTokenHash = hashDeviceToken(parsed.device_token);
  const attempt = parsed.submission_nonce
    ? createHash("sha256").update(parsed.submission_nonce.toLowerCase()).digest("hex")
    : null;
  // A random value can be erased from an anonymized vote without losing
  // replay protection on any installation that acknowledged it.
  const freshBinding = attempt ? randomUUID() : null;
  const deviceRef = adminFirestore.collection("device_users").doc(deviceTokenHash);
  const accountRef = userId ? adminFirestore.collection("user_aggregates").doc(userId) : null;
  const revision = userId ? randomUUID() : null;
  const deviceRevision = randomUUID();
  const questionRef = adminFirestore.collection("questions").doc(questionId);
  const clusterRef = adminFirestore.collection("answer_clusters").doc(cId);
  const submissions = adminFirestore.collection("submissions");
  const answers = submissions.where("question_id", "==", questionId);
  const submissionRef = submissions.doc();

  return adminFirestore.runTransaction(async (tx) => {
    if (userId && !await writableAccount(tx, userId)) {
      return NextResponse.json({ error: "unauthorized" }, { status: 401 });
    }
    const question = await tx.get(questionRef);
    if (question.data()?.status !== "live") {
      return NextResponse.json({ error: "question closed" }, { status: 409 });
    }

    // Reading and updating this installation's document serializes two taps
    // even when both requests initially find an empty submissions query.
    const device = await tx.get(deviceRef);
    const data = device.data();
    const attempts: AcceptedAttempt[] =
      data?.answer_question_id === questionId && Array.isArray(data.answer_attempts)
        ? data.answer_attempts : [];

    // Two signed-in devices lock different installation records. Serialize
    // them on a shared revision as well, even before the first score exists.
    if (accountRef) await tx.get(accountRef);

    // Match yesterday's lookup order. A shared installation may already
    // have an answer when someone replays their own vote from another phone.
    const byUser = userId ? await tx.get(answers.where("user_id", "==", userId)) : undefined;
    let prior = byUser?.docs.find((d) => isCounted(d.data().moderation_status));
    if (!prior) {
      const byDevice = await tx.get(answers.where("device_user_id", "==", deviceTokenHash));
      prior = byDevice.docs.find((d) => isCounted(d.data().moderation_status));
    }

    if (prior && !ownsVote(prior.data(), userId, deviceTokenHash)) {
      return NextResponse.json({ error: "already answered" }, { status: 409 });
    }

    // A delayed replay must not recreate a vote after the user withdrew it.
    const acknowledged = attempts.find((entry) => entry.hash === attempt);
    const binding = prior?.data().attempt_binding;
    if (acknowledged && (!binding || acknowledged.binding !== binding)) {
      return NextResponse.json({ error: "answer removed" }, { status: 409 });
    }
    // Each acknowledged UUID belongs to a specific vote. This includes a
    // new UUID replaying an existing vote from this device or another one.
    function recordAttempt(binding: string | null, owner: string | null) {
      tx.set(deviceRef, {
        // Serialize legacy clients too, without a timestamp shared with the vote.
        vote_revision: deviceRevision,
        linked_user_id: owner,
        device_token: FieldValue.delete(),
        answer_question_id: questionId,
        answer_attempts: attempt && binding ? [...attempts, { hash: attempt, binding }] : attempts,
      }, { merge: true });
    }

    const cluster = await tx.get(clusterRef);
    const count = cluster.exists ? cluster.data()?.submission_count : 0;
    if (prior) {
      if (prior.data().normalized_cluster_id !== cId || !hasVotes(count)) {
        return NextResponse.json({ error: "already answered" }, { status: 409 });
      }
      if (freshBinding && !acknowledged) {
        if (!binding) tx.update(prior.ref, { attempt_binding: freshBinding });
        // A guest vote stays anonymous even if the caller has since signed in.
        // Replaying an account vote from a different phone cannot claim this one.
        const votedHere = prior.data().device_user_id === deviceTokenHash;
        recordAttempt(binding || freshBinding, votedHere ? prior.data().user_id ?? null : null);
      } else if (prior.data().user_id == null && data?.linked_user_id != null) {
        tx.update(deviceRef, { linked_user_id: null });
      }
      return NextResponse.json({
        cluster_id: cId,
        submission_count: count,
        normalized_text: normalizedText,
        submission_id: prior.id,
      });
    }

    const now = FieldValue.serverTimestamp();
    if (hasVotes(count) && count < Number.MAX_SAFE_INTEGER) {
      tx.update(clusterRef, { submission_count: count + 1 });
    } else if (count === 0) {
      // Reset a legacy empty cluster, including its stale first-vote time.
      tx.set(clusterRef, {
        question_id: questionId,
        canonical_text: normalizedText,
        submission_count: 1,
        first_submission_at: now,
      });
    } else {
      return NextResponse.json({ error: "vote unavailable" }, { status: 503 });
    }

    recordAttempt(freshBinding, userId);
    if (accountRef) tx.set(accountRef, { vote_revision: revision }, { merge: true });
    tx.set(submissionRef, {
      question_id: questionId,
      user_id: userId,
      ...(freshBinding && { attempt_binding: freshBinding }),
      device_user_id: deviceTokenHash,
      raw_text: parsed.raw_text,
      normalized_cluster_id: cId,
      submitted_at: now,
      submitted_at_minute_of_day: minuteOfDay(new Date()),
      ip_hash: ipHash,
      dwell_ms: parsed.dwell_ms,
      moderation_status: "passed",
      ...(!verdict.skipped && { tier2_reviewed_at: now, tier2_score: verdict.score }),
    });

    return NextResponse.json({
      cluster_id: cId,
      submission_count: count + 1,
      normalized_text: normalizedText,
      submission_id: submissionRef.id,
    });
  });
}
