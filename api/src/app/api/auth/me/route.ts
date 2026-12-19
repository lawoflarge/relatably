import { z } from "zod";
import { requireAuth, getOrCreateUserDoc, getUserProfile } from "@/lib/auth";
import { isPlayer, limitSocial, socialJSON, unavailable } from "@/lib/social";

export const dynamic = "force-dynamic";

export async function GET(req: Request) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "profile", decoded.uid);
  if (limited) return limited;
  const profile = await getUserProfile(decoded.uid);
  return profile ? socialJSON(profile) : unavailable();
}

const Preference = z.strictObject({ is_public: z.boolean().optional() });

export async function POST(req: Request) {
  const decoded = await requireAuth(req, true);
  if (!decoded || !isPlayer(decoded.uid)) return socialJSON({ error: "unauthorized" }, 401);
  const limited = await limitSocial(req, "profile", decoded.uid);
  if (limited) return limited;

  // The original client posts no body. Such calls never opt a player in.
  const text = (await req.text()).trim();
  let preference;
  try {
    preference = Preference.parse(text ? JSON.parse(text) : {});
  } catch {
    return socialJSON({ error: "invalid request" }, 400);
  }
  const language = req.headers.get("accept-language")?.split(/[,;]/)[0]?.trim() ?? "";
  const locale = /^[a-z]{2,3}(-[a-z0-9]{2,8})*$/i.test(language) ? language : "en";
  const profile = await getOrCreateUserDoc(decoded.uid, locale, preference.is_public);
  return profile ? socialJSON(profile) : unavailable();
}
