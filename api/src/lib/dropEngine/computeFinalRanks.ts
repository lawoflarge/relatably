import { hasVotes } from "../votes";

export interface ClusterRankInput {
  id: string;
  submission_count: number;
}

export interface ClusterRankOutput {
  id: string;
  final_rank: number;
  final_pct_of_total: number;
}

/**
 * Sort by descending vote count. Break ties by ascending document ID.
 * Omit empty legacy clusters from the positions and the denominator.
 */
export function rankedClusters<T extends ClusterRankInput>(input: T[]): T[] {
  return input.filter((c) => hasVotes(c.submission_count)).sort((a, b) => {
    if (b.submission_count !== a.submission_count) {
      return b.submission_count - a.submission_count;
    }
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  });
}

export function computeFinalRanks(input: ClusterRankInput[], allVotes?: number): ClusterRankOutput[] {
  const sorted = rankedClusters(input);
  const visibleVotes = sorted.reduce((sum, c) => sum + c.submission_count, 0);
  const total = allVotes ?? visibleVotes;
  if (!Number.isSafeInteger(total) || total < visibleVotes) {
    throw new Error("Invalid reveal vote total");
  }
  return sorted.map((c, idx) => ({
    id: c.id,
    final_rank: idx + 1,
    final_pct_of_total: c.submission_count / total,
  }));
}
