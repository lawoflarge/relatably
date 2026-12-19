import { describe, it, expect } from "vitest";
import { computeFinalRanks } from "./computeFinalRanks";

describe("computeFinalRanks", () => {
  it("ranks clusters by submission_count descending starting at 1", () => {
    const ranks = computeFinalRanks([
      { id: "a", submission_count: 100 },
      { id: "b", submission_count: 300 },
      { id: "c", submission_count: 50 },
    ]);
    expect(ranks).toEqual([
      { id: "b", final_rank: 1, final_pct_of_total: 300 / 450 },
      { id: "a", final_rank: 2, final_pct_of_total: 100 / 450 },
      { id: "c", final_rank: 3, final_pct_of_total: 50 / 450 },
    ]);
  });

  it("breaks ties by lex-ascending id (deterministic)", () => {
    const ranks = computeFinalRanks([
      { id: "z", submission_count: 100 },
      { id: "a", submission_count: 100 },
      { id: "m", submission_count: 100 },
    ]);
    expect(ranks.map((r) => r.id)).toEqual(["a", "m", "z"]);
    expect(ranks.map((r) => r.final_rank)).toEqual([1, 2, 3]);
  });

  it("uses the full vote count even if only the top answers are archived", () => {
    const top = [{ id: "winner", submission_count: 70 }, { id: "next", submission_count: 20 }];
    expect(computeFinalRanks(top, 100).map(row => row.final_pct_of_total)).toEqual([0.7, 0.2]);
    expect(() => computeFinalRanks(top, 89)).toThrow("Invalid reveal vote total");
  });

  it("returns empty array for empty input", () => {
    expect(computeFinalRanks([])).toEqual([]);
  });

  it("handles a single cluster (rank 1, 100% of total)", () => {
    const ranks = computeFinalRanks([{ id: "solo", submission_count: 42 }]);
    expect(ranks).toEqual([
      { id: "solo", final_rank: 1, final_pct_of_total: 1 },
    ]);
  });

  it("omits empty and invalid answers from the positions and the total", () => {
    const hidden = [
      { id: "removed", submission_count: 0 },
      { id: "corrupt", submission_count: -1 },
      { id: "invalid", submission_count: NaN },
    ];
    expect(computeFinalRanks(hidden)).toEqual([]);
    expect(computeFinalRanks([...hidden, { id: "real", submission_count: 2 }])).toEqual([
      { id: "real", final_rank: 1, final_pct_of_total: 1 },
    ]);
  });
});
