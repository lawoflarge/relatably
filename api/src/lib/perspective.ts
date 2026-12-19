const TOXICITY_THRESHOLD = 0.85;
const SEVERE_TOXICITY_THRESHOLD = 0.50;
const ENDPOINT =
  "https://commentanalyzer.googleapis.com/v1alpha1/comments:analyze";

export interface ToxicityResult {
  verdict: "pass" | "block";
  score: number;
  skipped: boolean;
}

let cachedKey: string | undefined;

export function __resetPerspectiveForTest(): void {
  cachedKey = undefined;
}

function getKey(): string {
  if (!cachedKey) cachedKey = process.env.PERSPECTIVE_API_KEY;
  return cachedKey ?? "";
}

function validScore(score: unknown): score is number {
  return typeof score === "number" && score >= 0 && score <= 1;
}

export async function evaluateToxicity(text: string): Promise<ToxicityResult> {
  const key = getKey();
  if (!key) return { verdict: "pass", score: 0, skipped: true };

  // The local filter runs by itself only when this service is unconfigured.
  // A configured service must return a verdict before publication.
  const res = await fetch(`${ENDPOINT}?key=${encodeURIComponent(key)}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    signal: AbortSignal.timeout(5_000),
    body: JSON.stringify({
      comment: { text },
      languages: ["en"],
      doNotStore: true,
      requestedAttributes: { TOXICITY: {}, SEVERE_TOXICITY: {} },
    }),
  });
  if (!res.ok) throw new Error("moderation unavailable");

  const json = (await res.json()) as {
    attributeScores?: {
      TOXICITY?: { summaryScore?: { value?: unknown } };
      SEVERE_TOXICITY?: { summaryScore?: { value?: unknown } };
    };
  };
  const tox = json.attributeScores?.TOXICITY?.summaryScore?.value;
  const sev = json.attributeScores?.SEVERE_TOXICITY?.summaryScore?.value;
  if (!validScore(tox) || !validScore(sev)) throw new Error("invalid moderation scores");

  const block = tox >= TOXICITY_THRESHOLD || sev >= SEVERE_TOXICITY_THRESHOLD;
  return {
    verdict: block ? "block" : "pass",
    score: Math.max(tox, sev),
    skipped: false,
  };
}
