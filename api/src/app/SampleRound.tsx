"use client";

import { useState } from "react";
import styles from "./page.module.css";

const rounds = [
  {
    question: "what’s the best midnight snack?",
    answers: { pizza: 32, cereal: 19, pickles: 4, noodles: 17, fries: 8, "ice cream": 20 },
  },
  {
    question: "what always goes missing?",
    answers: { keys: 31, socks: 23, pens: 8, charger: 14, lid: 5, remote: 19 },
  },
  {
    question: "what fixes a bad day?",
    answers: { naps: 28, music: 21, tea: 5, dogs: 15, walks: 12, friends: 19 },
  },
];

export default function SampleRound() {
  const [index, setIndex] = useState(0);
  const [choice, setChoice] = useState<string | null>(null);
  const { question, answers } = rounds[index];
  const entries = Object.entries(answers);
  const selected = entries.find(([answer]) => answer === choice);

  return (
    <section id="sample" className={styles.demo} aria-labelledby="question">
      <div className={styles.round}>
        <div>
          <p className={styles.kicker}>Sample round {index + 1} of {rounds.length}</p>
          <h2 id="question" aria-live="polite">{question}</h2>
          <p className={styles.hint}>
            Pick a sticker to see how many of 100 made-up answers match. In the app, you write your own.
          </p>
        </div>
        <div className={styles.play}>
          <div role="group" aria-labelledby="question" className={styles.cloud}>
            {entries.map(([answer]) => (
              <button
                type="button"
                key={answer}
                aria-pressed={answer === choice}
                onClick={() => setChoice(answer)}
              >
                {answer}
              </button>
            ))}
          </div>
          <p role="status" className={styles.result}>
            {selected ? `“${selected[0]}” matches ${selected[1]} of 100 sample answers.` : "Your pick stays on this page."}
          </p>
          <button
            type="button"
            className={styles.next}
            onClick={() => {
              setChoice(null);
              setIndex((index + 1) % rounds.length);
            }}
          >
            {index === rounds.length - 1 ? "Back to the first question" : "Next sample question"} <span aria-hidden="true">→</span>
          </button>
        </div>
      </div>
    </section>
  );
}
