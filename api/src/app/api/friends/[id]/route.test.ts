import { beforeEach, describe, expect, it, vi } from "vitest";
import { params, records, request, resetSocial } from "../social-test-helpers";

vi.mock("@/lib/firebase", () => import("../social-test-helpers"));
import { DELETE } from "./route";

const remove = (user?: string, id = "legacy") =>
  DELETE(request("friends/" + id, user, undefined, "DELETE"), params(id));

describe("DELETE /api/friends/[id]", () => {
  beforeEach(() => {
    resetSocial("a", "b");
    records.set("friendships/legacy", { requester_id: "a", accepter_id: "b", status: "accepted" });
  });

  it("conceals relationships of other players", async () => {
    expect((await remove()).status).toBe(401);
    expect((await remove("revoked")).status).toBe(401);
    for (const id of ["missing", "legacy", "bad/id/path"]) {
      const result = await remove("c", id);
      expect(result.status).toBe(404);
      expect(await result.json()).toEqual({ error: "not found" });
    }
    expect(records.has("friendships/legacy")).toBe(true);
  });

  it.each(["a", "b"])("allows a party to remove the friendship including after profile deletion, %s", async (user) => {
    records.delete("users/b");
    expect((await remove(user)).status).toBe(200);
    expect(records.has("friendships/legacy")).toBe(false);
  });
});
