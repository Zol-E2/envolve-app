import { localDate } from "@/lib/week";

/**
 * Where a student is with one assignment, worked out from their lesson
 * attempts. Shared by the teacher's overview and the student's home card.
 *
 *   done        one attempt reached 80% of the lesson time, or the tutor
 *               closed the lesson properly
 *   stuck       the last attempt ended within 3 minutes, the microphone was
 *               blocked, the connection broke, or the lesson left its topic
 *               or was stopped for safety (20261107_lesson_safety.sql)
 *   inProgress  started, but neither of the above (or a lesson running now)
 *   notStarted  no attempt since the assignment was given
 *
 * "late" is a label on top: the due date has passed and it is not done.
 *
 * An assigned lesson cut short or not started because the student's minutes
 * for the day ran out (end_reason daily_limit) is never "stuck": it continues
 * tomorrow.
 *
 * A stuck lesson the teacher has marked as handled (teacher_ack_at,
 * 20261111_teacher_handled.sql) counts as in progress again, until the
 * student's next attempt is judged on its own.
 */

export type EndReason = "finished" | "left" | "mic_denied" | "error" | "off_topic" | "stopped" | "daily_limit";

export interface Attempt {
  student_id: string;
  assignment_id: string;
  started_at: string;
  ended_at: string | null;
  seconds: number | null;
  end_reason: EndReason | null;
  /** The teacher marked this (latest) lesson as handled; teachers' queries only */
  teacher_ack_at?: string | null;
}

export type LessonStatus = "stuck" | "inProgress" | "notStarted" | "done";

export type StatusDetail =
  | { kind: "left"; minutes: number }
  | { kind: "micDenied" }
  | { kind: "connection" }
  | { kind: "offTopic" }
  | { kind: "stopped" }
  | { kind: "learningNow" }
  | { kind: "handled" }
  /** Today's lesson minutes ran out (20261113_lesson_minutes.sql): not the student's doing */
  | { kind: "dailyLimit" }
  | { kind: "progress"; minutes: number; total: number }
  | { kind: "doneOn"; date: string };

export interface StudentProgress {
  status: LessonStatus;
  detail?: StatusDetail;
  late: boolean;
  /** When the student last did something with this assignment */
  lastActivity?: string;
}

export const DONE_SHARE = 0.8;
export const STUCK_SECONDS = 180;
/** A lesson with no end recorded this long after its planned end broke off */
const GRACE_MINUTES = 10;

/** Order on the teacher's screen: who needs help first */
export const STATUS_ORDER: Record<LessonStatus, number> = {
  stuck: 0,
  inProgress: 1,
  notStarted: 2,
  done: 3,
};

const isLate = (dueDate: string | null, now: Date) => !!dueDate && localDate(now) > dueDate;

export const computeProgress = (
  attempts: Attempt[],
  totalMinutes: number,
  dueDate: string | null,
  now = new Date()
): StudentProgress => {
  const result = judgeAttempts(attempts, totalMinutes, dueDate, now);
  if (result.status !== "stuck") return result;
  const latest = attempts.reduce<Attempt | null>(
    (last, a) => (!last || a.started_at > last.started_at ? a : last),
    null
  );
  if (!latest?.teacher_ack_at) return result;
  return { status: "inProgress", late: result.late, detail: { kind: "handled" }, lastActivity: result.lastActivity };
};

const judgeAttempts = (
  attempts: Attempt[],
  totalMinutes: number,
  dueDate: string | null,
  now: Date
): StudentProgress => {
  const total = Math.max(1, totalMinutes);
  if (attempts.length === 0) return { status: "notStarted", late: isLate(dueDate, now) };

  const sorted = [...attempts].sort((a, b) => a.started_at.localeCompare(b.started_at));
  const latest = sorted[sorted.length - 1];
  const lastActivity = latest.ended_at ?? latest.started_at;

  // A lesson that left its topic or was stopped never counts as done
  const finished = sorted.find(
    (a) =>
      a.end_reason === "finished" ||
      (a.end_reason !== "off_topic" && a.end_reason !== "stopped" && (a.seconds ?? 0) >= total * 60 * DONE_SHARE)
  );
  if (finished) {
    return {
      status: "done",
      late: false,
      detail: { kind: "doneOn", date: finished.ended_at ?? finished.started_at },
      lastActivity,
    };
  }

  const late = isLate(dueDate, now);
  const best = Math.max(...sorted.map((a) => a.seconds ?? 0));

  if (latest.end_reason === "daily_limit") {
    return { status: best > 0 ? "inProgress" : "notStarted", late, detail: { kind: "dailyLimit" }, lastActivity };
  }

  if (!latest.ended_at) {
    const minutesAgo = (now.getTime() - Date.parse(latest.started_at)) / 60000;
    if (minutesAgo < total + GRACE_MINUTES) {
      return { status: "inProgress", late, detail: { kind: "learningNow" }, lastActivity };
    }
    return { status: "stuck", late, detail: { kind: "connection" }, lastActivity };
  }
  if (latest.end_reason === "off_topic") {
    return { status: "stuck", late, detail: { kind: "offTopic" }, lastActivity };
  }
  if (latest.end_reason === "stopped") {
    return { status: "stuck", late, detail: { kind: "stopped" }, lastActivity };
  }
  if (latest.end_reason === "mic_denied") {
    return { status: "stuck", late, detail: { kind: "micDenied" }, lastActivity };
  }
  if (latest.end_reason === "error") {
    return { status: "stuck", late, detail: { kind: "connection" }, lastActivity };
  }
  const seconds = latest.seconds ?? 0;
  if (seconds < STUCK_SECONDS) {
    return {
      status: "stuck",
      late,
      detail: { kind: "left", minutes: Math.max(1, Math.round(seconds / 60)) },
      lastActivity,
    };
  }
  return {
    status: "inProgress",
    late,
    detail: { kind: "progress", minutes: Math.floor(best / 60), total },
    lastActivity,
  };
};

/** The end reason for an attempt the app is closing */
export const endReasonFor = (
  seconds: number,
  totalMinutes: number,
  { tutorClosed = false, failed = false } = {}
): EndReason => {
  if (failed) return "error";
  if (tutorClosed || seconds >= Math.max(1, totalMinutes) * 60 * DONE_SHARE) return "finished";
  return "left";
};
