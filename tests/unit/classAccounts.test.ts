import { describe, expect, it, vi } from "vitest";
import { cardUrl, readCardKey, readClassAccount } from "@/lib/classAccounts";

// The server helpers import the Supabase client, which these tests do not use
vi.mock("@/lib/supabase", () => ({ createSupabaseClient: () => null }));
const server = await import("@/lib/classAccounts.server");

const KEY = "user_2abcDEFghiJKLmno12.abcdefghijklmnopqrstuvwxyzABCDEF";

describe("login card key", () => {
  it("is read from the card's address or a bare key", () => {
    expect(readCardKey(cardUrl("https://envolve.hu", "hu", KEY))).toBe(KEY);
    expect(readCardKey(`#k=${KEY}`)).toBe(KEY);
    expect(readCardKey(KEY)).toBe(KEY);
  });

  it("rejects anything else", () => {
    expect(readCardKey("https://envolve.hu/hu/sign-in/card#k=user_x.short")).toBeNull();
    expect(readCardKey("hello")).toBeNull();
  });

  it("matches only its own hash", () => {
    const secret = server.newCardSecret();
    expect(server.cardSecretMatches(secret, server.hashCardSecret(secret))).toBe(true);
    expect(server.cardSecretMatches(server.newCardSecret(), server.hashCardSecret(secret))).toBe(false);
    expect(server.cardSecretMatches(secret, "not-a-hash")).toBe(false);
  });
});

describe("class account marker", () => {
  it("is read only when complete", () => {
    expect(readClassAccount({ classAccount: { classId: "c1", by: "user_t" } })).toEqual({ classId: "c1", by: "user_t" });
    expect(readClassAccount({ classAccount: { classId: "c1" } })).toBeNull();
    expect(readClassAccount(null)).toBeNull();
  });
});

describe("easy credentials", () => {
  it("makes plain usernames from names", () => {
    expect(server.newUsername("Máté S.")).toMatch(/^mate-s-\d{3}$/);
    expect(server.newUsername("!!!")).toMatch(/^diak-\d{3}$/);
  });

  it("makes two-word passwords that are easy to type and long enough", () => {
    for (let i = 0; i < 20; i++) {
      const password = server.newPassword("hu");
      expect(password).toMatch(/^[a-z]+-[a-z]+-\d{2}$/);
      expect(password.length).toBeGreaterThanOrEqual(8);
    }
  });

  it("gives a batch different pictures", () => {
    expect(new Set(server.pickAnimals(10)).size).toBe(10);
  });
});
