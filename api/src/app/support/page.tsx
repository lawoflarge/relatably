import Link from "next/link";
import PublicAnalytics from "../PublicAnalytics";

export const metadata = {
  title: "Support — Relatably",
  description: "How to play Relatably on iPhone, manage public scores, report an answer, block a player, or delete your account.",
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
  marginBottom: 12,
  fontSize: 16,
};

const link: React.CSSProperties = {
  color: "#aaff00",
  textDecoration: "underline",
  overflowWrap: "anywhere",
};

export default function SupportPage() {
  return (
    <main style={wrap}>
      <PublicAnalytics />
      <h1 style={h1}>Support</h1>
      <div style={sub}>Need help with Relatably? Email <a style={link} href="mailto:levin.schwab@gmx.de">levin.schwab@gmx.de</a>.</div>

      <nav aria-label="Support topics">
        <a style={link} href="#answers">Answers</a> ·{" "}
        <a style={link} href="#board">Board and Friends</a> ·{" "}
        <a style={link} href="#safety">Reports and blocks</a> ·{" "}
        <a style={link} href="#delete-account">Delete my account</a>
      </nav>

      <h2 id="answers" style={h2}>How do I play?</h2>
      <p style={p}>
        Open <b>Today</b> for the daily question. Confirm you’re 18 or older
        before playing. You can play as a guest. Type up to 280 characters
        and submit to see the live word cloud. Similar answers appear together.
        Other players can read your answer, so leave out personal details.
      </p>
      <p style={p}>
        A round stays open until the next question drops. If you answered,
        you’ll see the reveal once before the next question. Open <b>Archive</b>
        {" "}to revisit past rounds.
      </p>

      <h2 style={h2}>Can I change an answer?</h2>
      <p style={p}>
        In the live word cloud, tap <b>Delete my answer</b> and confirm
        with <b>Delete</b>. You can answer again while the round is open.
        The same words can stay visible if someone else submitted them too.
        Use the original device if you played as a guest, or the same account
        if you were signed in.
      </p>

      <h2 style={h2}>I didn’t get a notification</h2>
      <p style={p}>
        Check <b>Today</b> directly. The current iPhone app doesn’t sign you
        up for daily alerts. If you enabled alerts in an earlier version,
        you can manage them in iPhone Settings under <b>Notifications</b>
        {" "}if Relatably is listed.
      </p>

      <h2 id="board" style={h2}>Why can’t I see my score on the Board?</h2>
      <p style={p}>
        To earn points, open <b>Friends</b> and sign in with Apple before
        answering. Guest answers don’t earn points later. You can still
        read the public Board as a guest.
      </p>
      <p style={p}>
        Your profile starts private. To appear on the public Board, open
        {" "}<b>Friends → Review public sharing</b> and choose <b>Make public</b>.
        Anyone can then see your past and future scores, player ID, language,
        region, and handle or generated player name. The Board may show only
        part of the rankings.
      </p>
      <p style={p}>
        Both players need public profiles to connect. On the Board, tap
        {" "}<b>Add friend</b> below a player’s name, then <b>Send request</b>.
        To leave the public Board, choose <b>Make private</b> in Friends.
        This hides friendships and requests until you go public again.
        Your answers stay in the shared word cloud.
      </p>

      <h2 id="safety" style={h2}>How do I hide or report an answer?</h2>
      <p style={p}>
        Tap another player’s answer in the word cloud, tap <b>⋯</b> beside
        an answer in Archive, or choose <b>Hide or report</b> below the
        winning answer. <b>Hide this answer</b> hides it only on this device.
        To undo that, tap the answer in <b>Me → Hidden answers</b>.
      </p>
      <p style={p}>
        Choose <b>Report this answer</b> to send it for review. Look for
        {" "}<b>Report sent</b>. If the app can’t confirm the report, try again
        or use <b>Me → Report inappropriate content</b>. You can also email
        the question and answer to{" "}
        <a style={link} href="mailto:levin.schwab@gmx.de?subject=Report%20content">levin.schwab@gmx.de</a>.
        We act on reports within 24 hours of receipt under our{" "}
        <Link style={link} href="/tos">Terms of Service</Link>.
      </p>

      <h2 style={h2}>How do I block or report a player?</h2>
      <p style={p}>
        Tap <b>⋯</b> beside the player on the Board, then choose
        {" "}<b>Block this user</b> or <b>Report this user</b>. A block hides
        the player from the Board and Friends. It doesn’t report the player
        or remove answers from the word cloud.
      </p>
      <p style={p}>
        Guest blocks apply only to this device. When signed in, check the
        confirmation to see whether the account block went through. An account
        block also ends the friendship or pending request. In <b>Me</b>, check
        {" "}<b>Blocked on this device</b> and <b>Blocked for this account</b>
        {" "}separately. Tap a player to remove that block. Unblocking doesn’t
        restore a friendship.
      </p>

      <h2 id="delete-account" style={h2}>How do I delete my account?</h2>
      <ol style={{ marginLeft: 20, marginBottom: 12 }}>
        <li>Sign in through <b>Friends</b> with the Apple Account you used to play.</li>
        <li>Open <b>Me → Account → Delete account</b> and confirm.</li>
        <li>
          Verify with the same Apple Account when prompted. If the app can’t
          disconnect Apple, you can cancel or choose <b>Delete account anyway</b>
          {" "}and disconnect Apple manually.
        </li>
        <li>
          Wait for <b>Account deleted</b>. If deletion fails, retry in <b>Me</b>
          {" "}or email us, even if you already disconnected Apple.
        </li>
      </ol>
      <p style={p}>
        To disconnect Apple manually, open <b>Settings → your name → Sign in
        with Apple → Relatably</b> on your iPhone. Tap <b>Delete</b> and
        confirm. <a style={link} href="https://support.apple.com/en-us/102571">Apple’s instructions</a>
        {" "}cover this step. Disconnecting Apple, signing out, or uninstalling
        the app alone leaves your Relatably account in place.
      </p>
      <p style={p}>
        Deletion permanently removes your profile, scores, and friendships.
        Grouped answers can remain in the archive. To request deletion by
        email, send{" "}
        <a style={link} href="mailto:levin.schwab@gmx.de?subject=Delete%20my%20Relatably%20account">levin.schwab@gmx.de</a>
        {" "}a message titled “Delete my Relatably account” and include the email
        linked to your Apple Account. We’ll confirm deletion within 7 days.
      </p>
      <p style={p}>
        Guests have no account to delete. Your device identifier can survive
        a reinstall. For help with guest data, email us.
      </p>

      <h2 style={h2}>Where are my ad privacy options?</h2>
      <p style={p}>
        Relatably requests nonpersonalized ads. If Google offers privacy
        choices, open <b>Me → Ad privacy options</b> to review them.
        Read the <Link style={link} href="/privacy">Privacy Policy</Link>
        {" "}for details about ads, sharing, and data retention.
      </p>

      <h2 style={h2}>Contact</h2>
      <p style={p}>
        Levin Schwab<br />
        <a style={link} href="mailto:levin.schwab@gmx.de">levin.schwab@gmx.de</a><br />
        Germany
      </p>
    </main>
  );
}
