import { beforeEach, describe, expect, it, vi } from "vitest";
import { Timestamp } from "firebase-admin/firestore";
import { chunks, minuteCheck, publicPlayer, records, request, resetSocial, transactions } from "../friends/social-test-helpers";

vi.mock("@/lib/firebase", () => import("../friends/social-test-helpers"));
import { GET } from "./route";

const board = (qs = "", user?: string) => GET(request("leaderboard?" + qs, user));

function daily(user: string, score: number, rank: number, question = "today") {
  records.set("leaderboard_entries/entry-" + user, {
    user_id: user, question_id: question, score, daily_rank: rank, submitted_at: rank,
  });
}

describe("GET /api/leaderboard", () => {
  beforeEach(() => {
    resetSocial("a", "b", "c", "d", "demo-maya");
    records.set("questions/today", { status: "revealed", text: "question?", created_at: 20, scheduled_drop_at: Timestamp.fromMillis(2000) });
  });

  it("selects the most recent played round for both daily boards, ignoring the import date", async () => {
    records.set("questions/older", { status: "revealed", text: "question?", created_at: 40, scheduled_drop_at: Timestamp.fromMillis(1000) });
    records.set("questions/new", { status: "live", text: "question?", created_at: 50, scheduled_drop_at: Timestamp.fromMillis(3000) });
    daily("a", 21, 1);
    daily("b", 34, 1, "older");
    for (const scope of ["friends", "global"]) {
      const body = await (await board("period=daily&scope=" + scope, "a")).json();
      expect(body.entries).toMatchObject([{ user_id: "a", score: 21 }]);
    }
  });

  it("supports anonymous global access but never treats invalid credentials as anonymous", async () => {
    expect((await board("scope=friends")).status).toBe(401);
    expect((await board("scope=friends", "invalid")).status).toBe(401);
    expect((await board("scope=global", "invalid")).status).toBe(401);
    expect((await board("scope=global", "revoked")).status).toBe(401);
    const empty = request("leaderboard");
    empty.headers.set("authorization", "");
    expect((await GET(empty)).status).toBe(401);
    expect((await board("scope=other")).status).toBe(400);
    expect((await board("period=other")).status).toBe(400);
    const result = await board();
    expect(result.status).toBe(200);
    expect(result.headers.get("cache-control")).toBe("private, no-store");
    expect(result.headers.get("vary")).toBe("Authorization");
    expect(await result.json()).toEqual({ entries: [] });
  });

  it("returns empty data when scores are missing or entirely seeded, across all periods", async () => {
    records.delete("questions/today");
    expect(await (await board()).json()).toEqual({ entries: [] });
    records.set("questions/demo-reviewer-drop", { status: "revealed", text: "question?", created_at: 30, scheduled_drop_at: Timestamp.fromMillis(3000) });
    daily("demo-maya", 400, 1, "demo-reviewer-drop");
    records.set("user_aggregates/demo-maya", { alltime_score: 5500, weekly_score: 4000 });
    for (const period of ["daily", "weekly", "alltime"]) {
      expect(await (await board("period=" + period)).json()).toEqual({ entries: [] });
      expect(await (await board("scope=friends&period=" + period, "a")).json()).toEqual({ entries: [] });
    }
  });

  it("qualifies an empty score window when private players fill the scan limit", async () => {
    for (let i = 1; i <= 101; i++) {
      const id = "u" + i;
      records.set("users/" + id, i === 101 ? publicPlayer : { is_public: false });
      daily(id, 102 - i, i);
    }
    const result = await (await board("period=daily&limit=5")).json();
    expect(result).toEqual({ entries: [], partial: true });
    expect(transactions[0].has("users/u101")).toBe(false);
  });

  it("limits the public leaderboard before reading data and signals partial friends scores", async () => {
    minuteCheck.mockResolvedValueOnce({ ok: false, retryAfterMs: 700 });
    expect((await board()).status).toBe(429);
    expect(transactions).toHaveLength(0);
    for (let i = 1; i <= 101; i++) {
      const id = "u" + String(i).padStart(3, "0");
      records.set("users/" + id, publicPlayer);
      records.set("friendships/" + id, { requester_id: "a", accepter_id: id, status: "accepted" });
    }
    daily("u101", 100, 1);
    daily("u001", 50, 2);
    const result = await (await board("scope=friends", "a")).json();
    expect(result.partial).toBe(true);
    expect(result.entries).toEqual([{ user_id: "u001", handle: "player", locale: "en", score: 50, daily_rank: 2 }]);
    expect(transactions[0].has("users/u101")).toBe(false);
  });

  it("uses the last real reveal and exposes only public fields and authentic global ranks", async () => {
    records.set("questions/demo-reviewer-drop", { status: "revealed", text: "question?", created_at: 30, scheduled_drop_at: Timestamp.fromMillis(3000) });
    records.set("questions/seed", { status: "revealed", text: "question?", source: "demo_reviewer", created_at: 40, scheduled_drop_at: Timestamp.fromMillis(4000) });
    records.set("users/b", { ...publicPlayer, is_public: false });
    records.set("users/c", { ...publicPlayer, shadowbanned: true });
    records.set("users/d", { ...publicPlayer, handle: "D", private_note: "never return" });
    daily("demo-maya", 500, 1);
    daily("b", 400, 2);
    daily("c", 300, 3);
    daily("missing", 200, 4);
    daily("d", 100, 5);
    daily("a", 70, 0);
    const result = await (await board()).json();
    expect(result.entries).toEqual([
      { user_id: "d", score: 100, daily_rank: 5, handle: "D", locale: "en" },
      { user_id: "a", score: 70, handle: "a", locale: "en" },
    ]);
    expect((await (await board("limit=1")).json()).entries).toEqual([result.entries[0]]);
  });

  it("filters both block directions on signed global and friends views while preserving public access", async () => {
    records.set("users/a/blocked/b", {});
    records.set("users/c/blocked/a", {});
    records.set("friendships/out", { requester_id: "a", accepter_id: "b", status: "accepted" });
    records.set("friendships/in", { requester_id: "c", accepter_id: "a", status: "accepted" });
    records.set("friendships/pending", { requester_id: "a", accepter_id: "d", status: "pending" });
    for (const [i, id] of ["b", "c", "d", "a"].entries()) {
      daily(id, 100 - i, i + 1);
      records.set("user_aggregates/" + id, { alltime_score: 500 - i, weekly_score: 50 - i });
    }
    for (const period of ["daily", "alltime", "weekly"]) {
      const ids = async (viewer?: string, scope = "global") => {
        const res = await board("scope=" + scope + "&period=" + period, viewer);
        expect(res.headers.get("cache-control")).toBe("private, no-store");
        return (await res.json()).entries.map((row: { user_id: string }) => row.user_id);
      };
      expect(await ids()).toEqual(["b", "c", "d", "a"]);
      expect(await ids("a")).toEqual(["d", "a"]);
      expect(await ids("b")).toEqual(["b", "c", "d"]);
      expect(await ids("c")).toEqual(["b", "c", "d"]);
      expect(await ids("a", "friends")).toEqual(["a"]);
    }
  });

  it("keeps all-time scores ordered after excluding historical seeds and never fabricates ranks", async () => {
    records.set("user_aggregates/demo-maya", { alltime_score: 5000 });
    records.set("user_aggregates/a", { alltime_score: 3000 });
    records.set("user_aggregates/b", { alltime_score: 4000 });
    const res = await board("period=alltime&limit=2");
    expect((await res.json()).entries).toEqual([
      { user_id: "b", score: 4000, handle: "b", locale: "en" },
      { user_id: "a", score: 3000, handle: "a", locale: "en" },
    ]);
  });

  it("uses the original submission time while daily ranks are being written", async () => {
    records.set("friendships/in", { requester_id: "b", accepter_id: "a", status: "accepted" });
    for (const [id, time] of [["a", 9], ["b", 3]] as const) {
      records.set("leaderboard_entries/" + id, {
        user_id: id, question_id: "today", score: 50, daily_rank: 0, submitted_at: { toMillis: () => time },
      });
    }
    const result = await (await board("scope=friends", "a")).json();
    expect(result.entries).toEqual([
      { user_id: "b", handle: "b", score: 50, locale: "en" },
      { user_id: "a", handle: "a", score: 50, locale: "en" },
    ]);
  });

  it.each(["daily", "weekly", "alltime"])("limits friend queries to 30 players and merges %s scores", async (period) => {
    for (let i = 1; i <= 44; i++) {
      const id = "u" + i;
      const [from, to] = i % 2 ? ["a", id] : [id, "a"];
      records.set("users/" + id, publicPlayer);
      records.set("friendships/f" + i, { requester_id: from, accepter_id: to, status: "accepted" });
      daily(id, 100, 45 - i);
      records.set("user_aggregates/" + id, { weekly_score: i, alltime_score: i * 2 });
    }
    const result = await (await board("scope=friends&limit=2&period=" + period, "a")).json();
    expect(chunks).toEqual([30, 15]);
    expect(result.entries.map((row: { user_id: string }) => row.user_id)).toEqual(["u44", "u43"]);
  });
});
