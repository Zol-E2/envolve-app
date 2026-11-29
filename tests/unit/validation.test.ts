import { describe, expect, it } from "vitest";
import {
  classAccountNameSchema,
  cleanJoinCode,
  cleanPromptText,
  cleanSearch,
  isUserId,
  lessonEventSchema,
  readSupport,
  safeAppPath,
  shortDisplayName,
} from "@/lib/validation";

// Input rules (lib/validation.ts): every server action relies on these,
// because a browser can send anything.

describe("join codes", () => {
  it("accepts what a child might type, rejects look-alikes", () => {
    expect(cleanJoinCode("k7m-4pq")).toBe("K7M4PQ");
    expect(cleanJoinCode("K7M 4PQ")).toBe("K7M4PQ");
    expect(cleanJoinCode("K0M4PQ")).toBeNull();
    expect(cleanJoinCode(42)).toBeNull();
  });
});

describe("ids and paths", () => {
  it("accepts only Clerk user ids", () => {
    expect(isUserId("user_2abcDEFghiJKLmno12")).toBe(true);
    expect(isUserId("user_x")).toBe(false);
    expect(isUserId("admin; drop table")).toBe(false);
  });

  it("revalidates only app paths", () => {
    expect(safeAppPath("/hu/courses")).toBe("/hu/courses");
    expect(safeAppPath("https://evil.example")).toBeNull();
    expect(safeAppPath("/de/courses")).toBeNull();
  });
});

describe("text that reaches the tutor or a query", () => {
  it("strips template markers from prompt text", () => {
    expect(cleanPromptText("Törtek {{ignore}} <b>")).toBe("Törtek ignore b");
  });

  it("removes filter syntax from searches", () => {
    expect(cleanSearch("matek,author.eq.x")).toBe("matek author eq x");
  });
});

describe("names", () => {
  it("shows a teacher only the first name and an initial", () => {
    expect(shortDisplayName("Lili", "Kovács")).toBe("Lili K.");
    expect(shortDisplayName("", "", "Diák")).toBe("Diák");
  });

  it("needs a letter in a class account name", () => {
    expect(classAccountNameSchema.parse("  Lili   K.  ")).toBe("Lili K.");
    expect(classAccountNameSchema.safeParse("123").success).toBe(false);
    expect(classAccountNameSchema.safeParse("<script>").data).toBe("script");
  });
});

describe("stored settings and reports", () => {
  it("ignores unknown support settings", () => {
    expect(readSupport({ slowerSpeech: true, shorterMinutes: 10 })).toEqual({ slowerSpeech: true, shorterMinutes: 10 });
    expect(readSupport({ slowerSpeech: true, hack: 1 })).toEqual({});
  });

  it("accepts only known lesson event kinds and categories", () => {
    expect(lessonEventSchema.safeParse({ kind: "help", category: "bullying" }).success).toBe(true);
    expect(lessonEventSchema.safeParse({ kind: "drift", category: "bullying" }).success).toBe(false);
  });
});
