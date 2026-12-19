// Match whole words and phrases, including letters separated by punctuation
// or spaces. Only these trusted literals go into the pattern, never user text.
const BLOCKED = [
  "nigger", "niggar", "nigga", "faggot", "retard", "whitepower", "heilhitler",
  "kys", "killyourself", "killmyself", "killyou", "killhim", "killher", "killthem",
  "shootyou", "stabyou", "murderyou", "iwillhurtyou", "rapeyou", "godie", "youshoulddie",
  "killalljews", "killallblacks", "porn", "porno", "pornography", "pornhub",
  "blowjob", "sextape", "nudes", "sendnudes",
  "dickpic", "childporn", "fuckyou", "rape",
];
const separated = BLOCKED.map((word) => word.split("").join("[^\\p{L}\\p{N}]*"));
const abusive = new RegExp(
  "(?<![\\p{L}\\p{N}])(?:" + separated.join("|") + ")s?(?![\\p{L}\\p{N}])", "u",
);

const substitutions: Record<string, string> = {
  "0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s",
};

function sharesContact(text: string): boolean {
  // An @ time can start a word but cannot start inside an email address.
  const links = text
    .replace(/(^|\s)@(?:[01]?\d|2[0-3])(?::[0-5]\d)?(?:am|pm)?(?![\p{L}\p{N}_])/gu, "$1")
    .replace(/\s*(?:\[(?:dot|\.)\]|\(dot\)|。)\s*|\s+(?:\.|dot\b)\s*/g, ".")
    .replace(/\s*(?:\[at\]|\(at\))\s*/g, "@");
  // A dot alone also separates initials, names and sentences. Require a common
  // domain suffix or a URL path for links without a scheme or www prefix.
  return /@[\p{L}\p{N}_]|(?:https?|ftp)\s*:\s*\/|www\s*\./u.test(links)
    || /[\p{L}\p{N}]\.(?:com|org|net|me|io|app|co|de|uk|ly|gg|tv|ai|xyz|info|dev|social|link|[a-z]{2,63}(?=[/?#]))\b/u.test(links)
    || /(?:\p{Nd}[\s().-]*){9}\p{Nd}|\b\d{3}[-. ]\d{4}\b/u.test(text);
}

export function containsProfanity(text: string): boolean {
  if (!text || !text.trim()) return false;
  // Fold only the comparison copy. Keep the actual answer and cluster ID intact.
  const plain = text.normalize("NFKD").toLowerCase().replace(/[\p{M}\p{Cf}]/gu, "");
  if (!plain.trim() || sharesContact(plain) || abusive.test(plain)) return true;
  const folded = plain
    .replace(/[013457@$]/g, (c) => substitutions[c])
    .replace(/(?<=[a-z])!(?=[a-z])/g, "i");
  return folded !== plain && abusive.test(folded);
}
