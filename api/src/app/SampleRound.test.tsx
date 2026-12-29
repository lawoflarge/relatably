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
    }
  });

  it("keeps the home page's extra download action behind a choice", () => {
    const html = renderToStaticMarkup(
      <SampleRound><a href="/store">Get the app</a></SampleRound>,
    );
    expect(html).not.toContain('href="/store"');
  });
});
