import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { home, roundPath, rounds } from "./rounds";

describe("shareable examples", () => {
  it("only shares a fixed public path for each question", () => {
    const links = rounds.map(roundPath);
    expect(new Set(links).size).toBe(rounds.length);
    for (const link of links) expect(link).toMatch(/^\/play\/[a-z-]+$/);
  });

  it("keeps all displayed sample percentages honest", () => {
    for (const { answers } of rounds) {
      const counts: number[] = Object.values(answers);
      expect(counts).toHaveLength(6);
      expect(counts.every((count) => Number.isInteger(count) && count > 0)).toBe(true);
      expect(counts.reduce((sum, count) => sum + count, 0)).toBe(100);
    }
  });

  it("publishes each canonical question in both discovery files", () => {
    const sitemap = readFileSync("public/sitemap.xml", "utf8");
    const reference = readFileSync("public/llms.txt", "utf8");
    for (const round of rounds) {
      const link = new URL(roundPath(round), home).href;
      expect(sitemap).toContain("<loc>" + link + "</loc>");
      expect(reference).toContain("](" + link + ")");
    }
  });
});
