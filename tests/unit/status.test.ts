import { describe, expect, it } from "vitest";
import { computeProgress, endReasonFor, type Attempt } from "@/lib/teacher/status";

// Where a student is with an assignment (lib/teacher/status.ts): what the
// teacher's overview, the class page and the student's task card show.

const NOW = new Date("2026-11-20T12:00:00Z");

const attempt = (
  minutesAgo: number,
  seconds: number | null,
  endReason: Attempt["end_reason"],
  extra: Partial<Attempt> = {}
): Attempt => {
  const started = new Date(NOW.getTime() - minutesAgo * 60000);
  return {
    student_id: "user_test0000000001",
    assignment_id: "a1",
    started_at: started.toISOString(),
    ended_at: seconds === null ? null : new Date(started.getTime() + seconds * 1000).toISOString(),
    seconds,
    end_reason: endReason,
    ...extra,
  };
};

describe("computeProgress", () => {
  it("is not started without attempts", () => {
    expect(computeProgress([], 15, null, NOW).status).toBe("notStarted");
  });

  it("is late after the due date, unless done", () => {
    expect(computeProgress([], 15, "2026-11-19", NOW).late).toBe(true);
    expect(computeProgress([attempt(60, 900, "finished")], 15, "2026-11-19", NOW).late).toBe(false);
  });

  it("is done when the tutor closed the lesson or 80% of it was done", () => {
    expect(computeProgress([attempt(60, 300, "finished")], 15, null, NOW).status).toBe("done");
    expect(computeProgress([attempt(60, 12 * 60, "left")], 15, null, NOW).status).toBe("done");
  });

  it("never counts a lesson stopped for safety as done", () => {
    const stopped = computeProgress([attempt(60, 14 * 60, "stopped")], 15, null, NOW);
    expect(stopped.status).toBe("stuck");
    expect(stopped.detail).toEqual({ kind: "stopped" });
    expect(computeProgress([attempt(60, 14 * 60, "off_topic")], 15, null, NOW).detail).toEqual({ kind: "offTopic" });
  });

  it("is stuck after leaving within 3 minutes, a blocked microphone or a broken call", () => {
    expect(computeProgress([attempt(60, 90, "left")], 15, null, NOW)).toMatchObject({
      status: "stuck",
      detail: { kind: "left", minutes: 2 },
    });
    expect(computeProgress([attempt(60, 0, "mic_denied")], 15, null, NOW).detail).toEqual({ kind: "micDenied" });
    expect(computeProgress([attempt(60, 200, "error")], 15, null, NOW).detail).toEqual({ kind: "connection" });
  });

  it("is learning now while a lesson runs, and stuck when it never ended", () => {
    expect(computeProgress([attempt(5, null, null)], 15, null, NOW).detail).toEqual({ kind: "learningNow" });
    expect(computeProgress([attempt(60, null, null)], 15, null, NOW).detail).toEqual({ kind: "connection" });
  });

  it("is in progress after a longer try that did not finish", () => {
    expect(computeProgress([attempt(60, 6 * 60, "left")], 15, null, NOW)).toMatchObject({
      status: "inProgress",
      detail: { kind: "progress", minutes: 6, total: 15 },
    });
  });

  it("is never stuck when the day's minutes ran out (20261113)", () => {
    expect(computeProgress([attempt(60, 0, "daily_limit")], 15, null, NOW)).toMatchObject({
      status: "notStarted",
      detail: { kind: "dailyLimit" },
    });
    expect(computeProgress([attempt(60, 5 * 60, "daily_limit")], 15, null, NOW)).toMatchObject({
      status: "inProgress",
      detail: { kind: "dailyLimit" },
    });
  });

  it("counts a stuck lesson the teacher handled as in progress", () => {
    const handled = attempt(60, 60, "left", { teacher_ack_at: NOW.toISOString() });
    expect(computeProgress([handled], 15, null, NOW)).toMatchObject({
      status: "inProgress",
      detail: { kind: "handled" },
    });
  });
});

describe("endReasonFor", () => {
  it("tells finished, left and error apart", () => {
    expect(endReasonFor(13 * 60, 15)).toBe("finished");
    expect(endReasonFor(60, 15, { tutorClosed: true })).toBe("finished");
    expect(endReasonFor(60, 15)).toBe("left");
    expect(endReasonFor(600, 15, { failed: true })).toBe("error");
  });
});
