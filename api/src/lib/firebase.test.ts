import { afterEach, expect, it, vi } from "vitest";
import { deleteApp } from "firebase-admin/app";
import { getRemoteConfig } from "firebase-admin/remote-config";

vi.mock("firebase-admin/remote-config", () => ({
  getRemoteConfig: vi.fn(() => ({
    getTemplate: async () => ({
      parameters: { drop_enabled: { defaultValue: { value: "false" } } },
    }),
  })),
}));

afterEach(() => {
  vi.unstubAllEnvs();
  vi.resetModules();
});

it("keeps malformed credentials out of runtime errors", async () => {
  vi.stubEnv("FIREBASE_PROJECT_ID", "demo-relatably");
  vi.stubEnv("FIRESTORE_EMULATOR_HOST", undefined);
  vi.stubEnv("FIREBASE_SERVICE_ACCOUNT_JSON", "invalid-example");
  const { getAdminApp } = await import("./firebase");
  expect(getAdminApp).toThrow(/^Invalid Firebase service account$/);
});

it("keeps local credential paths out of runtime errors", async () => {
  vi.stubEnv("FIREBASE_PROJECT_ID", "demo-relatably");
  vi.stubEnv("FIRESTORE_EMULATOR_HOST", undefined);
  vi.stubEnv("FIREBASE_SERVICE_ACCOUNT_JSON", undefined);
  vi.stubEnv("FIREBASE_SERVICE_ACCOUNT_PATH", "absent-example.json");
  const { getAdminApp } = await import("./firebase");
  expect(getAdminApp).toThrow(/^Invalid Firebase service account$/);
});

it("imports routes without credentials and keeps admin requests closed", async () => {
  vi.stubEnv("FIREBASE_PROJECT_ID", undefined);
  const { GET } = await import("../app/api/admin/candidates/route");
  const { adminFirestore } = await import("./firebase");
  const response = await GET(new Request("http://localhost/api/admin/candidates", {
    headers: { authorization: "Bearer invalid" },
  }));
  expect(response.status).toBe(401);
  expect(() => adminFirestore.collection("questions")).toThrow("FIREBASE_PROJECT_ID");
});

it("initializes Remote Config first and shares the app with SDK clients", async () => {
  vi.stubEnv("FIREBASE_PROJECT_ID", "demo-relatably");
  vi.stubEnv("FIRESTORE_EMULATOR_HOST", "127.0.0.1:8787");
  const { getKillSwitch } = await import("./remoteConfig");
  const { getAdminApp, adminFirestore, adminAuth, adminMessaging } = await import("./firebase");
  try {
    expect(await getKillSwitch("drop_enabled", true)).toBe(false);
    const app = getAdminApp();
    expect(getRemoteConfig).toHaveBeenCalledWith(app);
    expect(adminFirestore.collection("questions").id).toBe("questions");
    expect(adminAuth.app).toBe(app);
    expect(adminMessaging.app).toBe(app);
  } finally {
    await deleteApp(getAdminApp());
  }
});
