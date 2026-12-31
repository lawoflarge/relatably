import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import SampleRound from "./SampleRound";
import { rounds } from "./rounds";

describe("sample round download", () => {
  it("shows a direct path to the app before a shared question is answered", () => {
    for (const round of rounds) {
      const html = renderToStaticMarkup(
        <SampleRound round={round}><a href="/store">Get the app</a></SampleRound>,
      );
      expect(html.match(/href="\/store"/g)).toHaveLength(1);
      expect(html).not.toContain('aria-pressed="true"');
      expect(html).toContain("100 fictional answers");
      expect(html).toContain("Play free as a guest on iPhone (18+)");
      expect(html).toContain("When the daily question unlocks");
      expect(html).toContain("DROP IT");
      expect(html).toContain("live word cloud");
    }
  });

  it("keeps the home page's extra download action behind a choice", () => {
    const html = renderToStaticMarkup(
      <SampleRound><a href="/store">Get the app</a></SampleRound>,
    );
    expect(html).not.toContain('href="/store"');
    expect(html).not.toContain("DROP IT");
  });
});
