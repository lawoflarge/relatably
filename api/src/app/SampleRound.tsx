"use client";

import { useState, type ReactNode } from "react";
import { home, roundPath, rounds, type Round } from "./rounds";
import styles from "./page.module.css";

function CopyQuestion({ round }: { round: Round }) {
  const [message, setMessage] = useState("");
  const href = new URL(roundPath(round), home).href;

  async function copy() {
    try {
      await navigator.clipboard.writeText(href);
      setMessage("Question link copied. Your pick stays private.");
    } catch {
      setMessage(href);
    }
  }

  return (
    <div className={styles.copyQuestion}>
      <button type="button" onClick={copy}>Copy question link</button>
      <p role="status">{message === href ? <a href={href}>{href}</a> : message}</p>
    </div>
  );
}

export default function SampleRound({ round, children }: { round?: Round; children: ReactNode }) {
  const [index, setIndex] = useState(0);
  const [choice, setChoice] = useState<string | null>(null);
  const current = round ?? rounds[index];
  const entries = Object.entries(current.answers);
  const selected = entries.find(([answer]) => answer === choice);
  const Heading = round ? "h1" : "h2";

  return (
    <section id="sample" className={styles.demo} aria-labelledby="question">
      <div className={styles.round}>
        <div>
          <p className={styles.kicker}>
            {round ? "Try a sample round" : `Sample round ${index + 1} of ${rounds.length}`}
          </p>
          <Heading id="question" aria-live="polite">{current.question}</Heading>
          <p className={styles.hint}>
            Pick one to see how many of 100 fictional answers match. In the app, everyone gets the same question in English.
          </p>
          <CopyQuestion key={current.slug} round={current} />
        </div>
        <div className={styles.play}>
          <div role="group" aria-labelledby="question" className={styles.cloud}>
            {entries.map(([answer, count]) => (
              <button
                type="button"
                key={answer}
                aria-pressed={answer === choice}
                onClick={() => setChoice(answer)}
              >
                {answer}
                {selected && <span> {count}%</span>}
              </button>
            ))}
          </div>
          <p role="status" className={styles.result}>
            {selected ? `“${selected[0]}” matches ${selected[1]} of 100 sample answers.` : "Your pick stays on this page."}
          </p>
          {(round || selected) && (
            <div className={styles.playNow}>
              <p>
                <strong>Play free as a guest on iPhone (18+)</strong><br />
                When the daily question unlocks, type your answer and tap <strong>DROP IT</strong> to see the live word cloud.
              </p>
              {children}
            </div>
          )}
          {!round && (
            <button
              type="button"
              className={styles.next}
              onClick={() => {
                setChoice(null);
                setIndex((index + 1) % rounds.length);
              }}
            >
              {index === rounds.length - 1 ? "Play again" : "Next sample question"} <span aria-hidden="true">→</span>
            </button>
          )}
        </div>
      </div>
    </section>
  );
}
