import { describe, it, expect, vi, beforeEach } from "vitest";
import type { Messaging } from "firebase-admin/messaging";
import { adminFirestore, adminMessaging } from "@/lib/firebase";
import { runFanoutPush } from "./runFanoutPush";

const { getDevices, sendEachForMulticast } = vi.hoisted(() => ({
  getDevices: vi.fn(),
  sendEachForMulticast: vi.fn<Messaging["sendEachForMulticast"]>(),
}));

vi.mock("@/lib/firebase", () => ({
  adminFirestore: { collection: () => ({ where: () => ({ get: getDevices }) }) },
  adminMessaging: { sendEachForMulticast },
}));

describe("runFanoutPush", () => {
  beforeEach(() => {
    vi.resetAllMocks();
  });

  it("does nothing if status didn't change to 'live'", async () => {
    const r = await runFanoutPush(adminFirestore, adminMessaging, {
      before: { status: "scheduled", text: "q" },
      after: { status: "scheduled", text: "q" },
    });

    expect(sendEachForMulticast).not.toHaveBeenCalled();
    expect(r).toEqual({ sent: 0, failed: 0, batches: 0 });
  });

  it("does nothing when status was already 'live' before", async () => {
    const r = await runFanoutPush(adminFirestore, adminMessaging, {
      before: { status: "live", text: "q" },
      after: { status: "live", text: "q" },
    });

    expect(sendEachForMulticast).not.toHaveBeenCalled();
    expect(r).toEqual({ sent: 0, failed: 0, batches: 0 });
  });

  it("fans out in 500-token batches when status flips scheduled → live", async () => {
    const tokens = Array.from({ length: 1234 }, (_, i) => `tok-${i}`);
    const docs = tokens.map((t) => ({ data: () => ({ fcm_token: t }) }));

    getDevices.mockResolvedValue({ docs });
    sendEachForMulticast.mockResolvedValue({
      successCount: 100,
      failureCount: 0,
      responses: [],
    });

    const r = await runFanoutPush(adminFirestore, adminMessaging, {
      questionId: "q-123",
      before: { status: "scheduled", text: "today's q" },
      after: { status: "live", text: "today's q" },
    });

    expect(sendEachForMulticast).toHaveBeenCalledTimes(3);
    const firstCall = sendEachForMulticast.mock.calls[0][0];
    expect(firstCall.tokens).toHaveLength(500);
    expect(firstCall.notification?.title).toMatch(/world is voting/i);
    expect(firstCall.notification?.body).toBe("today's q");
    expect(firstCall.data).toEqual({ questionId: "q-123" });
    expect(sendEachForMulticast.mock.calls[2][0].tokens).toHaveLength(234);
    expect(r).toEqual({ sent: 300, failed: 0, batches: 3 });
  });

  it("does nothing when there are zero device tokens", async () => {
    getDevices.mockResolvedValue({ docs: [] });

    const r = await runFanoutPush(adminFirestore, adminMessaging, {
      questionId: "q-123",
      before: { status: "scheduled", text: "q" },
      after: { status: "live", text: "q" },
    });

    expect(sendEachForMulticast).not.toHaveBeenCalled();
    expect(r).toEqual({ sent: 0, failed: 0, batches: 0 });
  });
});
