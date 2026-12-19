import { roundPath, rounds } from "./rounds";

const publicPaths = ["/", "/privacy", "/support", "/tos", ...rounds.map(roundPath)];

// Include this only on public pages. Never forward query strings or URL fragments.
const configure = `
  window.va = window.va || function () { (window.vaq = window.vaq || []).push(arguments); };
  window.va("beforeSend", function (event) {
    var url = new URL(event.url, location.origin);
    if (url.origin !== location.origin || !${JSON.stringify(publicPaths)}.includes(url.pathname)) return null;
    return { ...event, url: url.origin + url.pathname };
  });
`;

export default function PublicAnalytics() {
  return (
    <>
      <script dangerouslySetInnerHTML={{ __html: configure }} />
      <script defer src="/_vercel/insights/script.js" referrerPolicy="no-referrer" />
    </>
  );
}
