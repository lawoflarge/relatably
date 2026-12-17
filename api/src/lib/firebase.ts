import {
  initializeApp,
  getApps,
  cert,
  type App,
} from "firebase-admin/app";
import { getFirestore, type Firestore } from "firebase-admin/firestore";
import { getAuth, type Auth } from "firebase-admin/auth";
import { getMessaging, type Messaging } from "firebase-admin/messaging";
import * as path from "node:path";
import * as fs from "node:fs";

let app: App | undefined;

export function getAdminApp(): App {
  if (app) return app;
  if (getApps().length > 0) {
    app = getApps()[0];
    return app;
  }

  const projectId = process.env.FIREBASE_PROJECT_ID;
  if (!projectId) {
    throw new Error("FIREBASE_PROJECT_ID env var is required");
  }

  // When the FIRESTORE_EMULATOR_HOST env var is set the Admin SDK auto-routes
  // to the emulator and does not need real credentials.
  if (process.env.FIRESTORE_EMULATOR_HOST) {
    app = initializeApp({ projectId });
    return app;
  }

  // Vercel serverless has no persistent filesystem, so production reads the
  // service account from FIREBASE_SERVICE_ACCOUNT_JSON (env-var with the
  // entire JSON string). Local dev still supports FIREBASE_SERVICE_ACCOUNT_PATH.
  const serviceAccountJson = process.env.FIREBASE_SERVICE_ACCOUNT_JSON;
  const serviceAccountPath = process.env.FIREBASE_SERVICE_ACCOUNT_PATH;
  if (!serviceAccountJson && !serviceAccountPath) {
    throw new Error(
      "FIREBASE_SERVICE_ACCOUNT_JSON or FIREBASE_SERVICE_ACCOUNT_PATH must be set when not running against the emulator",
    );
  }

  let credential;
  try {
    const raw = serviceAccountJson || fs.readFileSync(path.resolve(serviceAccountPath!), "utf-8");
    credential = cert(JSON.parse(raw));
  } catch {
    // File, JSON and key parser errors can include paths or credential fragments.
    throw new Error("Invalid Firebase service account");
  }
  app = initializeApp({ credential, projectId });
  return app;
}

// Next imports every route during the build, before runtime credentials exist.
// Keep SDK methods bound to their real client, including private SDK state.
function lazyClient<T extends object>(create: (app: App) => T): T {
  let client: T | undefined;
  return new Proxy({} as T, {
    get(_, key) {
      const instance = (client ??= create(getAdminApp()));
      const value = Reflect.get(instance, key);
      return typeof value === "function" ? value.bind(instance) : value;
    },
  });
}

export const adminFirestore = lazyClient<Firestore>(getFirestore);
export const adminAuth = lazyClient<Auth>(getAuth);
export const adminMessaging = lazyClient<Messaging>(getMessaging);
