import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { AppStoreBadge, pageStyle } from "../../Marketing";
import PublicAnalytics from "../../PublicAnalytics";
import SampleRound from "../../SampleRound";
import { home, roundPath, rounds } from "../../rounds";
import styles from "../../page.module.css";

export const dynamicParams = false;
type Props = { params: Promise<{ slug: string }> };

export function generateStaticParams() {
  return rounds.map(({ slug }) => ({ slug }));
}

async function getRound(params: Props["params"]) {
  const { slug } = await params;
  return rounds.find((round) => round.slug === slug) ?? notFound();
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const round = await getRound(params);
  const url = new URL(roundPath(round), home).href;
  return {
    title: `${round.title} | Relatably`,
    description: round.description,
    alternates: { canonical: url },
    openGraph: {
      type: "website",
      title: round.question,
      description: round.description,
      url,
      images: [`/screens/${round.slug}.png`],
    },
  };
}

export default async function Play({ params }: Props) {
  const round = await getRound(params);
  return (
    <div className={pageStyle}>
      <header className={styles.header}>
        <Link className={styles.brand} href="/">Relatably</Link>
        <nav><a href="#friends">Play with friends</a></nav>
      </header>
      <main>
        <SampleRound key={round.slug} round={round}>
          <p>Answer today’s question in your own words on iPhone.</p>
          <AppStoreBadge campaign="relatably_round" />
        </SampleRound>
        <section id="friends" className={styles.faq} aria-labelledby="friends-heading">
          <div>
            <p className={styles.kicker}>Off-screen version</p>
            <h2 id="friends-heading">ask the group.</h2>
          </div>
          <div className={styles.instructions}>
            <p>{round.prompt}</p>
            <p><strong>One more question</strong><br />{round.followUp}</p>
            <p>The link opens the same question for everyone. Compare your picks in person or in your group chat. This page doesn’t collect votes or create a shared room.</p>
          </div>
        </section>
        <section className={styles.closer} aria-label="More sample rounds">
          <h2>try another.</h2>
          <div className={styles.related}>
            {rounds.filter((item) => item.slug !== round.slug).map((item) =>
              <Link key={item.slug} href={roundPath(item)}>{item.question}</Link>
            )}
          </div>
        </section>
      </main>
      <footer className={styles.footer}>
        <Link href="/">Daily game for iPhone</Link>
        <nav aria-label="Help and policies">
          <Link href="/support">Support</Link>
          <Link href="/privacy">Privacy</Link>
          <Link href="/tos">Terms</Link>
        </nav>
      </footer>
      <PublicAnalytics />
    </div>
  );
}
