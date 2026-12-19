// Older accepted submissions predate moderation_status.
export function isCounted(status: unknown): boolean {
  return status === "passed" || status === undefined;
}

// The installation identifier survives sign-out. It can only prove
// ownership of an anonymous vote, never one made with an account.
export function ownsVote(
  vote: Record<string, unknown>, userId: string | null, deviceHash: string | null,
): boolean {
  if (vote.deleted_by_user_at != null) return false;
  if (vote.user_id != null) return userId !== null && vote.user_id === userId;
  return deviceHash !== null && vote.device_user_id === deviceHash;
}

export function hasVotes(count: unknown): count is number {
  return typeof count === "number" && Number.isSafeInteger(count) && count > 0;
}
