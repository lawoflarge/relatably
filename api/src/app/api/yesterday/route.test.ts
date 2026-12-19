import { describe, it, expect, vi, beforeEach } from "vitest";

const adminFirestore = vi.hoisted(() => ({ collection: vi.fn() }));
const adminAuth = vi.hoisted(() => ({ verifyIdToken: vi.fn() }));
vi.mock("@/lib/firebase", () => ({ adminFirestore, adminAuth }));

import { Timestamp } from "firebase-admin/firestore";
import { GET } from "./route";
import { hashDeviceToken } from "@/lib/hash";

const buildRequest = (url: string) => new Request(url);

function questionQuery(docs: { id: string; data: () => object }[]) {
  return {
    where: vi.fn().mockReturnThis(),
    orderBy: vi.fn().mockReturnThis(),
    startAfter: vi.fn().mockReturnThis(),
    limit: vi.fn().mockReturnThis(),
    get: vi.fn().mockResolvedValue({ empty: !docs.length, docs }),
  };
}

describe("GET /api/yesterday", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("returns 404 when there is no revealed question", async () => {
    adminFirestore.collection.mockImplementation((name: string) => {
      if (name === "questions") return questionQuery([]);
      throw new Error(`unexpected ${name}`);
    });

    const res = await GET(buildRequest("http://localhost/api/yesterday"));
    expect(res.status).toBe(404);
    expect(res.headers.get("cache-control")).toBe("private, no-store");
  });

  it("ignores the active question and selects a played round using the scheduled date", async () => {
    const questions = questionQuery([
      { id: "live", data: () => ({ text: "new", status: "live", scheduled_drop_at: Timestamp.fromMillis(2000) }) },
      { id: "played", data: () => ({ text: "past", status: "revealed", scheduled_drop_at: Timestamp.fromMillis(1000) }) },
    ]);
    adminFirestore.collection.mockImplementation((name: string) => name === "questions" ? questions : questionQuery([]));
    const res = await GET(buildRequest("http://localhost/api/yesterday"));
    expect(await res.json()).toMatchObject({ id: "played", text: "past" });
    expect(questions.orderBy).toHaveBeenCalledWith("scheduled_drop_at", "desc");
  });

  it("returns yesterday's question text + top-10 clusters", async () => {
    const questionDoc = {
      id: "q-yesterday",
      data: () => ({ text: "what's the most overrated tourist trap?", status: "revealed", scheduled_drop_at: Timestamp.fromMillis(1000) }),
    };
    const clusterDocs = [
      { id: "gone", data: () => ({ canonical_text: "removed", submission_count: 0, final_rank: 1 }) },
      { id: "demo-1", data: () => ({ canonical_text: "demo", submission_count: 7, final_rank: 1, final_pct_of_total: 1 }) },
      { id: "old", data: () => ({ canonical_text: "missing", submission_count: 1, final_rank: 3 }) },
      { id: "invalid", data: () => ({ canonical_text: "wrong", submission_count: 2, final_rank: 4, final_pct_of_total: 1.5 }) },
      { id: "c-1", data: () => ({ canonical_text: "pisa tower", submission_count: 412381, final_rank: 1, final_pct_of_total: 0.32 }) },
      { id: "c-2", data: () => ({ canonical_text: "louvre", submission_count: 200000, final_rank: 2, final_pct_of_total: 0.15 }) },
    ];

    adminFirestore.collection.mockImplementation((name: string) => {
      if (name === "questions") return questionQuery([questionDoc]);
      if (name === "answer_clusters") {
        return {
          where: () => ({
            orderBy: () => ({
              limit: () => ({
                get: vi.fn().mockResolvedValue({ empty: false, docs: clusterDocs }),
              }),
            }),
          }),
        };
      }
      throw new Error(`unexpected ${name}`);
    });

    const res = await GET(buildRequest("http://localhost/api/yesterday"));
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(body.id).toBe("q-yesterday");
    expect(body.text).toBe("what's the most overrated tourist trap?");
    expect(body.top_clusters).toHaveLength(2);
    expect(body.top_clusters[0]).toEqual({
      id: "c-1",
      canonical_text: "pisa tower",
      submission_count: 412381,
      final_rank: 1,
      final_pct_of_total: 0.32,
    });
    expect(body.self_cluster_id).toBeNull();
  });

  it.each([
    [null, null], ["other", null], ["owner", "mine"],
  ])("returns a signed-in self ID on a shared device only to its owner (%s)", async (uid, expected) => {
    if (uid) adminAuth.verifyIdToken.mockResolvedValue({ uid });
    const rows = {
      questions: [{ id: "q", data: () => ({ text: "question", status: "revealed", scheduled_drop_at: Timestamp.fromMillis(1000) }) }],
      answer_clusters: [],
      submissions: [{ id: "s", data: () => ({
        user_id: "owner", device_user_id: hashDeviceToken("shared"), normalized_cluster_id: "mine",
      }) }],
    };
    adminFirestore.collection.mockImplementation((name: keyof typeof rows) => ({
      where: vi.fn().mockReturnThis(),
      orderBy: vi.fn().mockReturnThis(),
      limit: vi.fn().mockReturnThis(),
      startAfter: vi.fn().mockReturnThis(),
      get: vi.fn(async () => ({ docs: rows[name] })),
    }));
    const req = new Request("http://localhost/api/yesterday", { headers: { "X-Device-Token": "shared" } });
    if (uid) req.headers.set("Authorization", "Bearer identity");
    const res = await GET(req);
    expect(res.status).toBe(200);
    expect((await res.json()).self_cluster_id).toBe(expected);
    expect(res.headers.get("vary")).toContain("Authorization");
    expect(res.headers.get("cache-control")).toBe("private, no-store");
  });

  it("rejects an invalid supplied identity before any lookup", async () => {
    adminAuth.verifyIdToken.mockRejectedValueOnce(new Error("expired"));
    const req = new Request("http://localhost/api/yesterday", {
      headers: { Authorization: "Bearer expired", "X-Device-Token": "shared" },
    });
    const res = await GET(req);
    expect(res.status).toBe(401);
    expect(adminAuth.verifyIdToken).toHaveBeenCalledWith("expired", true);
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    expect(adminFirestore.collection).not.toHaveBeenCalled();
  });

  it("includes self_cluster_id when device_token query param is provided and matches", async () => {
    const questionDoc = {
      id: "q-yesterday",
      data: () => ({ text: "q", status: "revealed", scheduled_drop_at: Timestamp.fromMillis(1000) }),
    };
    const clusterDocs = [
      { id: "c-1", data: () => ({ canonical_text: "pisa tower", submission_count: 100, final_rank: 1, final_pct_of_total: 1 }) },
    ];
    const byDevice = vi.fn(() => ({
      get: vi.fn(async () => ({ docs: submissionDocs })),
    }));
    const submissionDocs = [
      { data: () => ({ normalized_cluster_id: "blocked", moderation_status: "blocked" }) },
      { data: () => ({ normalized_cluster_id: "c-self-cluster-id", device_user_id: hashDeviceToken("raw-dev-1") }) },
    ];

    adminFirestore.collection.mockImplementation((name: string) => {
      if (name === "questions") return questionQuery([questionDoc]);
      if (name === "answer_clusters") {
        return {
          where: () => ({
            orderBy: () => ({
              limit: () => ({
                get: vi.fn().mockResolvedValue({ empty: false, docs: clusterDocs }),
              }),
            }),
          }),
        };
      }
      if (name === "submissions") {
        return {
          where: () => ({
            where: byDevice,
          }),
        };
      }
      throw new Error(`unexpected ${name}`);
    });

    const res = await GET(
      buildRequest("http://localhost/api/yesterday?device_token=raw-dev-1"),
    );
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(body.self_cluster_id).toBe("c-self-cluster-id");
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    expect(byDevice).toHaveBeenCalledWith("device_user_id", "==", hashDeviceToken("raw-dev-1"));
    submissionDocs.pop();
    const hidden = await GET(new Request("http://localhost/api/yesterday?device_token=stale", {
      headers: { "X-Device-Token": "current" },
    }));
    expect(byDevice).toHaveBeenLastCalledWith("device_user_id", "==", hashDeviceToken("current"));
    expect(hidden.headers.get("vary")).toContain("X-Device-Token");
    expect((await hidden.json()).self_cluster_id).toBeNull();
  });
});
