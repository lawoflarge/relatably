import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  metadataBase: new URL("https://relatably.vercel.app"),
  title: "Relatably | Daily Question and Word Cloud Game for iPhone",
  description:
    "Answer one question a day in Relatably. Watch a live word cloud form, see which answers match yours, and compare with friends. Free on iPhone.",
  itunes: { appId: "6768082631" },
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
