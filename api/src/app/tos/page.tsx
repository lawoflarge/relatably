import Link from "next/link";
import PublicAnalytics from "../PublicAnalytics";

export const metadata = {
  title: "Terms of Service — Relatably",
  description: "Terms of use for Relatably, including the user-generated content policy.",
};

const wrap: React.CSSProperties = {
  maxWidth: 720,
  margin: "0 auto",
  padding: "48px 20px 96px",
  fontFamily: "system-ui, -apple-system, Arial, sans-serif",
  color: "#ededed",
  background: "#0a0a0a",
  minHeight: "100vh",
  lineHeight: 1.55,
};

const h1: React.CSSProperties = {
  fontSize: 32,
  fontWeight: 800,
  letterSpacing: -0.5,
  marginBottom: 8,
};

const sub: React.CSSProperties = {
  color: "#888",
  fontSize: 14,
  marginBottom: 40,
};

const h2: React.CSSProperties = {
  fontSize: 20,
  fontWeight: 700,
  marginTop: 32,
  marginBottom: 12,
};

const p: React.CSSProperties = {
  margin: "0 0 12px",
  fontSize: 16,
};

const liStyle: React.CSSProperties = { margin: "6px 0" };

const link: React.CSSProperties = {
  color: "#aaff00",
  textDecoration: "underline",
  overflowWrap: "anywhere",
};

export default function TermsOfServicePage(): React.ReactElement {
  return (
    <main style={wrap}>
      <PublicAnalytics />
      <h1 style={h1}>Terms of Service</h1>
      <p style={sub}>Last updated December 19, 2026. Terms dated May 13, 2026.</p>

      <p style={p}>
        By using Relatably (the &quot;app&quot;) you agree to these terms. If you do not agree, do not use the app.
      </p>

      <h2 style={h2}>1. The service</h2>
      <p style={p}>
        Relatably is a daily question game. Each round opens with the same
        question for everyone. You submit a short answer and can see similar
        answers grouped in a public word cloud. You can play as a guest.
        Sign in with Apple to earn points. Public scores and friend requests
        require opting in to public sharing in Friends. Keeping your profile
        private does not make your answers private.
      </p>

      <h2 style={h2}>2. Eligibility</h2>
      <p style={p}>
        You must be 17 years of age or older to use Relatably. By using the app you confirm that you
        meet this minimum age requirement.
      </p>
      <p style={p}>
        The iPhone app has an additional age check. To play, you must
        confirm you are 18 or older.
      </p>

      <h2 style={h2}>3. Acceptable use &mdash; zero tolerance for objectionable content</h2>
      <p style={p}>
        Relatably has zero tolerance for objectionable content or abusive users.
        You agree not to submit, share, or attempt to share any of the following.
      </p>
      <ul style={{ marginLeft: 20 }}>
        <li style={liStyle}>Illegal, threatening, harassing, hateful, or defamatory content</li>
        <li style={liStyle}>Sexual or pornographic content, including content that sexualizes minors</li>
        <li style={liStyle}>Content promoting self-harm, violence, or terrorism</li>
        <li style={liStyle}>Content infringing copyrights or trademarks you do not own</li>
        <li style={liStyle}>Personal information about other people without their consent</li>
        <li style={liStyle}>Spam, scams, or attempts to manipulate the word cloud at scale</li>
      </ul>
      <p style={p}>
        We reserve the right to remove any content that violates this policy and to remove
        (&quot;eject&quot;) accounts that submit it. We act on reports of objectionable content or abusive
        behavior within 24 hours of receipt.
      </p>

      <h2 style={h2}>4. Reporting content</h2>
      <p style={p}>
        Tap another player’s answer in the word cloud, tap <b>⋯</b> beside
        an answer in Archive, or choose <b>Hide or report</b> below the
        winning answer. Choose <b>Report this answer</b>. To report a player,
        tap <b>⋯</b> beside their name on the Board and choose <b>Report
        this user</b>. Hiding an answer or blocking a player alone does
        not send a report.
      </p>
      <p style={p}>
        We review every report and, when we agree it violates these terms,
        we remove the content and disable the account that submitted it
        within 24 hours. You can also report from outside the app by emailing
        {" "}<a href="mailto:levin.schwab@gmx.de" style={link}>levin.schwab@gmx.de</a>.
      </p>

      <h2 style={h2}>5. Your content</h2>
      <p style={p}>
        You retain all rights to the text you submit. You grant Relatably a non-exclusive,
        worldwide, royalty-free license to display and cluster your submission inside the daily
        word cloud and the archive of past word clouds.
      </p>
      <p style={p}>
        During a live round, choose <b>Delete my answer</b> and confirm to
        remove your submission immediately. Other players’ matching answers
        can remain visible. To request removal from an earlier round or get
        help if the control is unavailable, <Link href="/support" style={link}>contact support</Link>.
      </p>

      <h2 style={h2}>6. Account deletion</h2>
      <p style={p}>
        You can delete your account at any time under <b>Me → Account →
        Delete account</b>. Deletion permanently removes your profile,
        leaderboard entries, and friend connections. We remove identifying
        links from your past signed-in submissions and replace their original
        text. Grouped answers and counts remain in the archive.
      </p>
      <p style={p}>
        The app attempts to revoke the Sign in with Apple link during
        deletion. If revocation fails, you can choose <b>Delete account
        anyway</b> and disconnect Apple manually. Disconnecting Apple alone
        does not delete your Relatably account. See the{" "}
        <Link href="/support#delete-account" style={link}>account deletion instructions</Link>.
      </p>

      <h2 style={h2}>7. Disclaimer of warranties</h2>
      <p style={p}>
        Relatably is provided &quot;as is&quot;, without warranty of any kind. We do not guarantee that
        the daily drop will happen on any specific day or that the service will be uninterrupted.
      </p>

      <h2 style={h2}>8. Limitation of liability</h2>
      <p style={p}>
        To the maximum extent permitted by law, Relatably is not liable for any indirect,
        incidental, or consequential damages arising from your use of the app.
      </p>

      <h2 style={h2}>9. Changes</h2>
      <p style={p}>
        We may update these terms. The &quot;last updated&quot; date at the top of this page reflects the
        most recent change. Continued use of the app after a change constitutes acceptance.
      </p>

      <h2 style={h2}>10. Contact</h2>
      <p style={p}>
        Send questions or content reports to <a href="mailto:levin.schwab@gmx.de" style={link}>levin.schwab@gmx.de</a>.
      </p>
    </main>
  );
}
