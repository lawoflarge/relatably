import { beforeEach, describe, expect, it, vi } from "vitest";
import { hashDeviceToken } from "@/lib/hash";
import { GET } from "./route";

const { db, authenticate } = vi.hoisted(() => ({
  db: { collection: vi.fn(), runTransaction: vi.fn() },
  authenticate: vi.fn(),
}));
vi.mock("@/lib/firebase", () => ({
  adminFirestore: db, adminAuth: { verifyIdToken: authenticate },
}));

const readTime = { seconds: 100, nanoseconds: 0 };
const question = vi.fn();
const read = vi.fn();
const select = vi.fn();
const device = hashDeviceToken("shared");
const guest = { user_id: null, device_user_id: device, normalized_cluster_id: "c1" };
const signed = { ...guest, user_id: "owner", normalized_cluster_id: "c2" };
const empty = { question_id: "q1", submission_id: null, cluster_id: null };
const url = "https://example.invalid/api/questions/today/vote";

type Row = Record<string, unknown>;
let votes: Row[];
let cluster: Row | undefined;

function request(auth?: string, installation: string | null = "shared", query = "?question_id=q1") {
  const headers = new Headers();
  if (auth) headers.set("Authorization", "Bearer " + auth);
  if (installation !== null) headers.set("X-Device-Token", installation);
  return new Request(url + query, { headers });
}

async function lookup(req: Request, status = 200) {
  const response = await GET(req);
  expect(response.status).toBe(status);
  expect(response.headers.get("cache-control")).toBe("private, no-store");
  expect(response.headers.get("vary")).toContain("Authorization");
  expect(response.headers.get("vary")).toContain("X-Device-Token");
  return response.json();
}

describe("GET /api/questions/today/vote", () => {
  beforeEach(() => {
    vi.resetAllMocks();
    authenticate.mockImplementation(async (uid) => ({ uid }));
    votes = [guest];
    cluster = { question_id: "q1", submission_count: 7 };
    question.mockResolvedValue({ readTime, data: () => ({ status: "live" }) });
    db.collection.mockImplementation((name: string) => {
      if (name === "questions") return { doc: (id: string) => {
        expect(id).toBe("q1");
        return { get: question };
      } };
      if (name === "answer_clusters") return { doc: (id: string) => id };
      if (name !== "submissions") throw new Error("unexpected collection");
      return {
        where: (key: string, op: string, id: string) => {
          expect([key, op, id]).toEqual(["question_id", "==", "q1"]);
          return {
            where: (field: string, condition: string, value: string) => {
              expect(condition).toBe("==");
              return { select: (...fields: string[]) => {
                select(...fields);
                return { field, value };
              } };
            },
          };
        },
      };
    });
    read.mockImplementation(async (ref) => {
      if (typeof ref === "string") return { data: () => cluster };
      const docs = votes
        .map((row, i) => ({ id: "s" + i, data: () => row }))
        .filter((d) => d.data()[ref.field] === ref.value);
      return { docs };
    });
    db.runTransaction.mockImplementation((fn) => fn({ get: read }));
  });

  it("restores anonymous relaunches with only the IDs at a fresh read-only snapshot", async () => {
    votes = [{ ...guest, raw_text: "private", ip_hash: "private", dwell_ms: 5000 }];
    expect(await lookup(request())).toEqual({ question_id: "q1", submission_id: "s0", cluster_id: "c1" });
    expect(db.runTransaction).toHaveBeenCalledWith(expect.any(Function), { readOnly: true, readTime });
    expect(read).toHaveBeenCalledWith({ field: "device_user_id", value: device });
    expect(read).toHaveBeenCalledWith("c1");
    expect(select).toHaveBeenCalled();
    expect(select.mock.calls[0]).not.toContain("raw_text");
  });

  it("prefers an account vote from another phone to the local anonymous answer", async () => {
    votes = [guest, { ...signed, device_user_id: hashDeviceToken("another") }];
    expect(await lookup(request("owner"))).toEqual({ question_id: "q1", submission_id: "s1", cluster_id: "c2" });
    expect(read).toHaveBeenCalledWith("c2");
    expect(read).not.toHaveBeenCalledWith({ field: "device_user_id", value: device });
  });

  it("restores a signed-in answer even without an installation header", async () => {
    votes = [signed];
    expect(await lookup(request("owner", null))).toEqual({ question_id: "q1", submission_id: "s0", cluster_id: "c2" });
  });

  it.each([undefined, "another"])("does not restore someone else's vote on the same installation (%s)", async (uid) => {
    votes = [signed];
    expect(await lookup(request(uid))).toEqual(empty);
    expect(read).not.toHaveBeenCalledWith("c2");
  });

  it("supports an anonymous answer made before sign-in", async () => {
    expect(await lookup(request("owner"))).toEqual({ question_id: "q1", submission_id: "s0", cluster_id: "c1" });
  });

  it("rejects expired authentication before the anonymous lookup", async () => {
    authenticate.mockRejectedValueOnce(new Error("expired"));
    await lookup(request("expired"), 401);
    expect(authenticate).toHaveBeenCalledWith("expired", true);
    expect(db.collection).not.toHaveBeenCalled();
  });

  it("requires a credential", async () => {
    await lookup(request(undefined, null), 401);
    expect(db.collection).not.toHaveBeenCalled();
  });

  it.each(["", "?question_id=", "?question_id=q1&question_id=q2", "?question_id=q%2Fx", "?question_id=q1&device_token=stale"])(
    "rejects malformed or unexpected parameters before a read (%s)", async (query) => {
      await lookup(request(undefined, "shared", query), 400);
      expect(db.collection).not.toHaveBeenCalled();
    },
  );

  it.each(["scheduled", "revealed", undefined])("does not recover a stale or missing question (%s)", async (status) => {
    question.mockResolvedValueOnce({ data: () => status ? { status } : undefined });
    await lookup(request(), 409);
    expect(db.runTransaction).not.toHaveBeenCalled();
  });

  it("distinguishes confirmed deletion from a read failure", async () => {
    votes = [];
    expect(await lookup(request())).toEqual(empty);
    read.mockRejectedValueOnce(new Error("internal details"));
    const failed = await lookup(request(), 503);
    expect(failed).not.toHaveProperty("submission_id");
    expect(JSON.stringify(failed)).not.toContain("internal details");
  });

  it.each([
    { moderation_status: "blocked" }, { moderation_status: "pending" },
    { deleted_by_user_at: 10 }, { normalized_cluster_id: "" }, { normalized_cluster_id: "a/b" },
  ])("excludes uncounted, anonymized or invalid submissions", async (row) => {
    votes = [{ ...guest, ...row }];
    expect(await lookup(request())).toEqual(empty);
  });

  it.each([undefined, { question_id: "q1", submission_count: 0 }, { question_id: "other", submission_count: 9 }])(
    "does not restore a missing, empty, or mismatched cluster", async (data) => {
      cluster = data;
      expect(await lookup(request())).toEqual(empty);
    },
  );
});
