import Image from "next/image";
import type { Metadata } from "next";
import { Bagel_Fat_One, Hanken_Grotesk } from "next/font/google";
import PublicAnalytics from "./PublicAnalytics";
import SampleRound from "./SampleRound";
import icon from "./icon.png";
import styles from "./page.module.css";

const APP_STORE_URL = "https://apps.apple.com/us/app/relatably/id6768082631?pt=128877661&ct=site_relatably&mt=8";

const HOME = "https://relatably.vercel.app/";
const description =
  "Relatably is a free daily question game for iPhone. Write your own answer and see similar replies group together in a live word cloud.";

const display = Bagel_Fat_One({ weight: "400", subsets: ["latin"], variable: "--display" });
const body = Hanken_Grotesk({ subsets: ["latin"] });

export const metadata: Metadata = {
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
    a: "Everyone gets the same question at a shared, unpredictable time each day. Open the app and type one answer in your own words. Similar answers group together in a live word cloud. Bigger stickers mean more people gave that answer.",
  },
  {
    q: "Can I play without an account?",
    a: "Yes. You can answer and see the word cloud without signing in. Sign in with Apple to add friends and compare scores on the daily, weekly, and all-time leaderboards.",
  },
  {
    q: "When can I see yesterday’s results?",
    a: "The previous round ends when the next question drops. If you answered that round, you’ll see the reveal once before the new question. The Archive lets you revisit past questions.",
  },
  {
    q: "Is Relatably free?",
    a: "Yes. Relatably is free to download and play on iPhone with iOS 17 or later. There’s no subscription. The app may show ads.",
  },
];

const software = {
  "@context": "https://schema.org",
  "@type": "MobileApplication",
  name: "Relatably",
  operatingSystem: "iOS 17 or later",
  applicationCategory: "SocialNetworkingApplication",
  url: HOME,
  downloadUrl: APP_STORE_URL,
  description,
  screenshot: [HOME + "screens/board.webp", HOME + "screens/archive.webp"],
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

function AppStoreBadge() {
  return (
    <a className={styles.badge} href={APP_STORE_URL}>
      <Image
        src="/app-store-badge.svg"
        alt="Download Relatably on the App Store"
        width={168}
        height={56}
        unoptimized
      />
    </a>
  );
}

export default function Home() {
  return (
    <div className={`${styles.page} ${display.variable} ${body.className}`}>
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
              One question drops for everyone each day. Type your answer in Relatably and
              watch matching takes group together in a live word cloud.
            </p>
            <div className={styles.download}>
              <AppStoreBadge />
              <p>Free to play<br />iOS 17 or later</p>
            </div>
          </div>

          <figure className={styles.preview}>
            <div className={styles.phones}>
              <svg className={styles.rays} width="80" height="74" viewBox="0 0 80 74" aria-hidden="true">
                <path d="M13 38 9 9M34 45 53 11M48 62 73 52" />
              </svg>
              <a href="/screens/board.webp" className={styles.board} aria-label="Enlarge the example leaderboard">
                <picture>
                  <source
                    srcSet="/screens/board-560.webp 560w, /screens/board-840.webp 840w"
                    sizes="(max-width: 50rem) min(38vw, 195px), 250px"
                  />
                  <Image
                    src="/screens/board.webp"
                    width={1320}
                    height={2868}
                    alt="Relatably’s daily leaderboard with sample scores and a friends filter."
                    unoptimized
                    loading="eager"
                    fetchPriority="high"
                  />
                </picture>
              </a>
              <a href="/screens/archive.webp" className={styles.archive} aria-label="Enlarge the question archive">
                <picture>
                  <source
                    srcSet="/screens/archive-560.webp 560w, /screens/archive-840.webp 840w"
                    sizes="(max-width: 50rem) min(35vw, 176px), 226px"
                  />
                  <Image
                    src="/screens/archive.webp"
                    width={1320}
                    height={2868}
                    alt="The Archive showing past questions, including “What’s a gift that secretly means I don’t know you?”"
                    unoptimized
                    loading="eager"
                  />
                </picture>
              </a>
            </div>
            <figcaption>In the iPhone app · Example scores · Tap to enlarge</figcaption>
          </figure>
        </section>

        <SampleRound />

        <section id="faq" aria-labelledby="faq-heading" className={styles.faq}>
          <h2 id="faq-heading">good to know.</h2>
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
