import Image from "next/image";
import { Bagel_Fat_One, Hanken_Grotesk } from "next/font/google";
import styles from "./page.module.css";

const display = Bagel_Fat_One({ weight: "400", subsets: ["latin"], variable: "--display" });
const body = Hanken_Grotesk({ subsets: ["latin"] });
export const pageStyle = `${styles.page} ${display.variable} ${body.className}`;

export const appStoreURL = "https://apps.apple.com/app/id6768082631?pt=128877661&ct=site_relatably&mt=8";

export function AppStoreBadge({ campaign }: { campaign?: "relatably_sample" | "relatably_round" }) {
  const link = new URL(appStoreURL);
  if (campaign) link.searchParams.set("ct", campaign);
  return (
    <a className={styles.badge} href={link.href}>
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
