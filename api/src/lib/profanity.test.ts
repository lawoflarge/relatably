import { describe, it, expect } from "vitest";
import { containsProfanity } from "./profanity";

describe("containsProfanity", () => {
  it("blocks the n-word and variants", () => {
    expect(containsProfanity("nigger")).toBe(true);
    expect(containsProfanity("n1gger")).toBe(true);
    expect(containsProfanity("NIGGER")).toBe(true);
  });

  it("blocks slurs we don't want in a wordcloud", () => {
    expect(containsProfanity("faggot")).toBe(true);
    expect(containsProfanity("retard")).toBe(true);
  });

  it("blocks blatant violent content", () => {
    expect(containsProfanity("kill yourself")).toBe(true);
    expect(containsProfanity("kys")).toBe(true);
  });

  it.each([
    "I’ll k!ll y0u", "k i l l  yourself", "I will shoot you", "go d.i.e",
    "I will hurt you", "I'm gonna m.u.r.d.e.r you", "kill them",
    "ＫＹＳ", "k\u200bys", "n.1.g.g.4", "fággots", "white power",
    "p0rn", "send n u d e s", "blowjob", "s3x tape", "r@pe you", "pornhub",
  ])("rejects a threat, slur or explicit answer (%s)", (text) => {
    expect(containsProfanity(text)).toBe(true);
  });

  it.each([
    "name@example.test", "name [at] mail [dot] org", "@contact_me",
    "name@7.example", "@7cakes", "@123456", "join our discord.gg/team",
    "example.social", "example.co.uk", "example.travel/path",
    "www.example.test", "https://example.test", "example.com/path",
    "join me on t.me/example", "example[.]com", "example dot com",
    "bit . ly/ab", "https : //example.test", "example。com", "２０２５５５０１１８",
    "call +44 20 7946 0000", "(202) 555-0118", "2025550118", "555-0118",
  ])("keeps contact information and links out of the cloud (%s)", (text) => {
    expect(containsProfanity(text)).toBe(true);
  });

  it.each([
    "a", "OK!", "5", "42", "2026", "5.99", "123456", "24/7", "2026-12-19",
    "1999–2001", "3,000,000", "Pizza @ 7", "🥐", "👩‍👩‍👦", "東京", "café", "niño",
    "coffee. ice cream!", "grape juice", "classical", "Essex", "skyscraper",
    "kill time", "shooting stars", "kill the lights", "killjoy",
    "polka dot dress", "the red dot on my phone", "dot product", "OK. Me too!",
    "Pizza @7", "Class @10", "Meet @7pm", "Bus @19:30", "Mr.Bean", "Dr.Pepper",
    "J.Crew", "St.Louis", "C.Ronaldo", "eat.sleep.repeat", "雨。sunshine",
  ])("preserves ordinary replies (%s)", (text) => {
    expect(containsProfanity(text)).toBe(false);
  });

  it("does NOT block normal text containing substrings", () => {
    expect(containsProfanity("classics")).toBe(false);
    expect(containsProfanity("scunthorpe")).toBe(false);
    expect(containsProfanity("pisa tower")).toBe(false);
  });

  it("does NOT block mild language we consider acceptable Gen Z register", () => {
    expect(containsProfanity("damn")).toBe(false);
    expect(containsProfanity("hell")).toBe(false);
    expect(containsProfanity("crap")).toBe(false);
  });

  it("handles empty + whitespace", () => {
    expect(containsProfanity("")).toBe(false);
    expect(containsProfanity("   ")).toBe(false);
  });
});
