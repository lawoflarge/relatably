import Link from "next/link";
import PublicAnalytics from "../PublicAnalytics";

export const metadata = {
  title: "Privacy Policy — Relatably",
  description: "How Relatably handles public answers, guest play, Sign in with Apple, ads, shared cards, and account deletion.",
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

const ul: React.CSSProperties = {
  marginLeft: 20,
  marginBottom: 12,
};

const link: React.CSSProperties = {
  color: "#aaff00",
  textDecoration: "underline",
  overflowWrap: "anywhere",
};

export default function PrivacyPage() {
  return (
    <main style={wrap}>
      <PublicAnalytics />
      <h1 style={h1}>Privacy Policy</h1>
      <div style={sub}>
        Effective October 11, 2026. Operated by Levin Schwab in Germany.
        {" "}<a style={link} href="mailto:levin.schwab@gmx.de">levin.schwab@gmx.de</a>
      </div>

      <p style={p}>
        You can play Relatably’s daily question as a guest. <b>Answers are
        public even when your profile is private.</b> We group similar answers
        in the word cloud and past rounds can appear in the archive. Keep
        personal details out of your answers.
      </p>

      <h2 style={h2}>Visits to this website</h2>
      <p style={p}>
        We use Vercel Web Analytics on the public website to count visitors and page views.
        We remove query strings and fragments from the page URL before sending it.
        The sample rounds use fictional answers. Your picks stay on the page and are
        never sent to analytics or submitted to Relatably.
      </p>

      <h2 style={h2}>1. What we collect and why</h2>
      <p style={p}>
        <b>Answers.</b> We store the text you submit, a version we use to group
        answers, the question, the time you submitted, and how long you spent
        before submitting. We also record moderation results, scoring data,
        and identifiers for detecting duplicate submissions and retries.
        We associate signed-in submissions with your account.
      </p>
      <p style={p}>
        <b>Device identifier.</b> If there’s no saved identifier, the iPhone app
        creates a random one and saves it in the iOS Keychain. It can survive
        a reinstall. The app keeps existing identifiers so guests can manage
        earlier answers. An older installation may still use Apple’s identifier
        for vendor (IDFV).
      </p>
      <p style={p}>
        The app sends this identifier over HTTPS. Our server receives it
        before generating a SHA-256 hash. The hash lets us recognize the same
        device, limit duplicate votes, and find your answer for the reveal
        or withdrawal. Earlier device registrations may still contain the
        original identifier. Current registration and accepted submission
        updates remove that older value from the device record.
      </p>
      <p style={p}>
        <b>Network information.</b> Our hosting providers receive your IP
        address when you connect. We use a hash of the address to limit
        requests and help prevent abuse. We store the hash with submissions,
        reports, and sharing events.
      </p>
      <p style={p}>
        <b>Optional account.</b> Sign in with Apple requests your name and
        email address. Apple may provide a relay address if you hide your
        email. We use Apple and Firebase identifiers for authentication.
        An account lets us keep scores, friend requests, friendships, and
        account blocks. Guest answers don’t earn points retroactively.
      </p>
      <p style={p}>
        <b>Reports.</b> When you report an answer or a player, we store what
        you reported, any reason you provide, the time, the review status,
        device and IP hashes, and your account ID if signed in. If the app
        can’t read the saved device identifier, it can use a temporary one
        to submit a report.
      </p>
      <p style={p}>
        <b>Earlier notification registrations.</b> If a previous version
        registered your device for alerts, we may still have its Firebase
        Cloud Messaging token for notifications. You can turn off alerts
        in iPhone Settings under <b>Notifications</b> if Relatably is listed.
      </p>

      <h2 style={h2}>2. Your choices</h2>
      <p style={p}>
        <b>Public scores.</b> Profiles start private. In <b>Friends → Review
        public sharing</b>, choosing <b>Make public</b> lets anyone see your
        past and future scores, player ID, language, region, and handle or
        generated player name on the Board. Both players need public profiles
        for friend requests. Choose <b>Make private</b> to leave the public
        Board and hide friendships and requests until you opt in again.
        This does not withdraw your answers.
      </p>
      <p style={p}>
        <b>On your iPhone.</b> The app saves your acceptance of the terms,
        hidden answers, and local blocks on your device. These lists can
        include answer text, player names, identifiers, and dates. Hiding
        an answer on one device leaves it visible to others. Signed-in
        players can also block someone across their account. See{" "}
        <Link style={link} href="/support#safety">how to hide, block, or report</Link>.
        The game doesn’t require your contacts, camera, microphone, photo
        library, or precise location.
      </p>
      <p style={p}>
        <b>Sharing a card.</b> A card can show your answer, the question,
        other answers, or your result. You choose where to send it in the
        iPhone share sheet. The receiving app handles what you share under
        its own policies. The App Store link uses a common campaign label
        so Apple can report campaign results. The link contains no player ID.
      </p>
      <p style={p}>
        When iOS reports a completed share, the app sends the question ID,
        card type, and a generic system share label. Our server records the
        time, IP hash, and an internal referral code. Events from other
        versions may include a destination category or signed-in account ID.
        A completed share doesn’t tell us whether anyone downloaded the app.
      </p>

      <h2 style={h2}>3. Services that process data</h2>
      <p style={p}>
        <b>Google AdMob.</b> The iPhone app requests nonpersonalized ads
        and may show a full-screen ad after a reveal. Google’s User Messaging
        Platform checks which privacy choices apply. When available, open
        {" "}<b>Me → Ad privacy options</b> to review those choices.
      </p>
      <p style={p}>
        Even for nonpersonalized ads, Google’s advertising software may
        process IP addresses, approximate location inferred from IP, device
        and app identifiers, ad interactions, and diagnostics for ad delivery,
        measurement, and fraud prevention. See{" "}
        <a style={link} href="https://developers.google.com/admob/ios/privacy/data-disclosure">Google’s iOS data disclosures</a>
        {" "}and <a style={link} href="https://policies.google.com/technologies/ads">advertising policies</a>.
      </p>
      <ul style={ul}>
        <li>
          <a style={link} href="https://firebase.google.com/support/privacy">Google Firebase</a>
          {" "}provides authentication and Firestore storage for answers, accounts,
          social features, and reports. Cloud Messaging handles older notification registrations.
        </li>
        <li>
          <a style={link} href="https://vercel.com/legal/privacy-policy">Vercel</a>
          {" "}hosts our website and backend and receives requests and network metadata.
        </li>
        <li>
          When enabled, <a style={link} href="https://sentry.io/privacy/">Sentry</a>
          {" "}receives server error details such as stack traces.
        </li>
        <li>
          Our server filters submitted text. When configured, it also sends
          answer text to <a style={link} href="https://policies.google.com/privacy">Google Perspective</a>
          {" "}for toxicity scoring and asks Google not to store it.
        </li>
      </ul>

      <h2 style={h2}>Recommendations for our other apps</h2>
      <p style={p}>
        In <b>Me</b>, the app can fetch up to three recommendations for our
        other apps. The choices depend on the app you’re using, App Store
        availability, and iOS compatibility. We don’t use your personal data
        or in-app activity to pick them. Icons load from Apple’s image servers.
        An App Store link identifies the source app and placement without
        identifying a player.
      </p>
      <p style={p}>
        We count qualified views and successful opens in aggregate. The
        service stores daily counts by source app, recommended app, placement,
        configuration revision, and optional presentation variant. It does
        not store account, advertising, device, or persistent visitor IDs or
        personal profiles. It doesn’t receive private app content. These
        counts can’t tell us who installed an app.
      </p>
      <p style={p}>
        <a style={link} href="https://supabase.com/privacy">Supabase</a>
        {" "}hosts the recommendation service and receives an IP address for
        delivery and security. Our aggregate counter doesn’t store it.
        {" "}<a style={link} href="https://www.apple.com/legal/privacy/">Apple’s privacy policy</a>
        {" "}covers Apple sign-in, icon requests, and App Store visits.
      </p>

      <h2 style={h2}>4. Data retention</h2>
      <p style={p}>
        We retain submissions, hashed device IDs, and aggregated word clouds
        indefinitely to keep past rounds available. During a live round,
        choose <b>Delete my answer</b> to withdraw your submission. Other
        players’ matching answers can still appear.
      </p>
      <p style={p}>
        Account deletion removes your profile, scores, friend links, pending
        requests, account block list, and linked sharing events. We unlink
        registered devices and remove reporter identifiers from reports you
        filed while signed in. The reports remain available for moderation.
      </p>
      <p style={p}>
        For signed-in submissions, we replace the original text with a deletion
        marker and clear account, device, and IP identifiers. Grouped answer
        text and counts remain in the archive. Deleting your account does
        not remove answers submitted separately as a guest.
      </p>

      <h2 style={h2}>5. Children</h2>
      <p style={p}>
        The iPhone app asks you to confirm you’re 18 or older before playing.
        We do not knowingly collect data from children under 13. Parents who
        believe their child has used Relatably can email us and we will delete
        any associated identifier.
      </p>

      <h2 style={h2}>6. Your rights (GDPR / CCPA)</h2>
      <p style={p}>
        Email <a style={link} href="mailto:levin.schwab@gmx.de">levin.schwab@gmx.de</a> to request
        access to, correction of, or erasure of your personal data, including
        guest data. You can also delete a signed-in account in
        {" "}<b>Me → Account → Delete account</b>. We will permanently delete
        your signed-in identity, friend connections, and leaderboard entries
        within 30 days.
      </p>
      <p style={p}>
        The app tries to disconnect Sign in with Apple during deletion. If
        that fails, you can choose to proceed and disconnect Apple manually.
        Disconnecting Apple alone doesn’t delete your Relatably account.
        See the <Link style={link} href="/support#delete-account">account deletion instructions</Link>.
      </p>

      <h2 style={h2}>7. Changes to this policy</h2>
      <p style={p}>
        We will post any changes to this URL. Material changes will be
        announced in-app at next launch.
      </p>

      <h2 style={h2}>8. Contact</h2>
      <p style={p}>
        Levin Schwab<br />
        <a style={link} href="mailto:levin.schwab@gmx.de">levin.schwab@gmx.de</a><br />
        Germany
      </p>
    </main>
  );
}
