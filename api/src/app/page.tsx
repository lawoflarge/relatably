import Image from "next/image";
import type { Metadata } from "next";
import Link from "next/link";
import { AppStoreBadge, appStoreURL, pageStyle } from "./Marketing";
import { home as HOME, roundPath, rounds } from "./rounds";
import PublicAnalytics from "./PublicAnalytics";
import SampleRound from "./SampleRound";
import icon from "./icon.png";
import styles from "./page.module.css";

const description =
  "Relatably is a free daily question game for iPhone. Write one answer, see which replies match in a live word cloud and compare scores with friends.";

export const metadata: Metadata = {
  description,
  alternates: { canonical: HOME },
  openGraph: {
    title: "Relatably | Are you the only one?",
    description,
    type: "website",
    url: HOME,
  },
};

const faqs = [
  {
    q: "How do I play Relatably?",
    a: "Everyone gets the same question at a shared, unpredictable time each day. Open the app and type one answer in your own words. Matching answers form a live word cloud. A bigger sticker means more votes.",
  },
  {
    q: "Can I play without an account?",
    a: "Yes. You can play as a guest. To send a friend request or appear on the daily or all-time Board, sign in with Apple and choose a public profile. Your answers appear in the shared word cloud even when your profile is private.",
  },
  {
    q: "How do I play a question game in a group chat?",
    a: "Open a sample question and copy its link. Have everyone pick a sticker before comparing answers in your chat. No account is needed. The examples on this site are fictional and don’t collect your group’s answers.",
  },
  {
    q: "When can I see yesterday’s results?",
    a: "The previous round ends when the next question drops. If you answered that round, you’ll see the reveal once before the new question. The Archive lets you revisit past questions.",
  },
  {
    q: "Is Relatably free?",
    a: "Yes. The English-language iPhone game is free to play on iOS 17 or later. It asks players to confirm they’re at least 18. There’s no subscription. The app may show ads.",
  },
];

const software = {
  "@context": "https://schema.org",
  "@type": "MobileApplication",
  name: "Relatably",
  operatingSystem: "iOS 17 or later",
  applicationCategory: "SocialNetworkingApplication",
  url: HOME,
  downloadUrl: appStoreURL,
  inLanguage: "en",
  description,
  screenshot: ["cloud", "vote", "board", "archive"].map((id) => HOME + "screens/" + id + ".webp"),
  offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
};

const faq = {
  "@context": "https://schema.org",
  "@type": "FAQPage",
  mainEntity: faqs.map(({ q, a }) => ({
    "@type": "Question",
    name: q,
    acceptedAnswer: { "@type": "Answer", text: a },
  })),
};

export default function Home() {
  return (
    <div className={pageStyle}>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(software) }} />
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(faq) }} />

      <header className={styles.header}>
        <div className={styles.brand}>
          <Image src={icon} width={44} height={44} alt="" unoptimized />
          Relatably
        </div>
        <nav aria-label="On this page">
          <a href="#sample">Try a round</a>
          <a href="#faq">FAQ</a>
        </nav>
      </header>

      <main>
        <section className={styles.hero} data-geo-definition="relatably" aria-labelledby="intro">
          <div className={styles.copy}>
            <p className={styles.kicker}>
              <span aria-hidden="true">✦</span> Daily question game for iPhone
            </p>
            <h1 id="intro">are you the <em>only one?</em></h1>
            <p className={styles.lead}>
              Pizza or ice cream at midnight? Type your own answer to one daily question.
              Watch matching answers grow in a live word cloud.
            </p>
            <div className={styles.download}>
              <AppStoreBadge />
              <p>Free · 18+<br />iOS 17 or later</p>
            </div>
          </div>

          <figure className={styles.preview}>
            <div className={styles.phones}>
              <svg className={styles.rays} width="80" height="74" viewBox="0 0 80 74" aria-hidden="true">
                <path d="M13 38 9 9M34 45 53 11M48 62 73 52" />
              </svg>
              <a href="/screens/cloud.webp" className={styles.board} aria-label="Enlarge the example word cloud">
                <picture>
                  <source
                    srcSet="/screens/cloud-560.webp 560w, /screens/cloud-840.webp 840w, /screens/cloud.webp 1320w"
                    sizes="(max-width: 50rem) min(40vw, 195px), 250px"
                  />
                  <Image
                    src="/screens/cloud.webp"
                    width={1320}
                    height={2868}
                    alt="A midnight snack word cloud. Pizza, ice cream and four more answers appear as stickers."
                    unoptimized
                    loading="eager"
                    fetchPriority="high"
                  />
                </picture>
              </a>
              <a href="/screens/vote.webp" className={styles.archive} aria-label="Enlarge the example daily question">
                <picture>
                  <source
                    srcSet="/screens/vote-560.webp 560w, /screens/vote-840.webp 840w, /screens/vote.webp 1320w"
                    sizes="(max-width: 50rem) min(36vw, 176px), 226px"
                  />
                  <Image
                    src="/screens/vote.webp"
                    width={1320}
                    height={2868}
                    alt="A player entering pizza in response to the midnight snack question."
                    unoptimized
                    loading="eager"
                  />
                </picture>
              </a>
            </div>
            <figcaption>iPhone preview · Sample round · Tap to enlarge</figcaption>
          </figure>
        </section>

        <SampleRound>
          <p>Try the live question on iPhone.</p>
          <AppStoreBadge campaign="relatably_sample" />
        </SampleRound>

        <section className={styles.questions} aria-labelledby="samples-heading">
          <h2 id="samples-heading">ask your friends.</h2>
          <p>Send a question without giving away your answer.</p>
          <div className={styles.related}>
            {rounds.map((round) =>
              <Link key={round.slug} href={roundPath(round)}>{round.question}</Link>
            )}
          </div>
        </section>

        <section id="faq" aria-labelledby="faq-heading" className={styles.faq}>
          <div>
            <h2 id="faq-heading">good to know.</h2>
            <div className={styles.examples}>
              <a href="/screens/archive.webp">Preview the Archive</a>
              <a href="/screens/board.webp">See an example Board</a>
            </div>
          </div>
          <div>
            {faqs.map(({ q, a }) => (
              <details key={q}>
                <summary>{q}</summary>
                <p>{a}</p>
              </details>
            ))}
          </div>
        </section>

        <section className={styles.closer} aria-labelledby="get">
          <h2 id="get">what’s your take?</h2>
          <AppStoreBadge />
        </section>
      </main>

      <footer className={styles.footer}>
        <a href="https://lawoflarge.app/en/apps/relatably">Relatably by Law of Large</a>
        <nav aria-label="Help and policies">
          <a href="/support">Support</a>
          <a href="/privacy">Privacy</a>
          <a href="/tos">Terms</a>
        </nav>
      </footer>
      <PublicAnalytics />
    </div>
  );
}
