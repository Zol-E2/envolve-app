"use server";

import { auth } from "@clerk/nextjs/server";
import { revalidatePath } from "next/cache";
import { createSupabaseClient } from "../supabase";
import { requireAdmin } from "../admin/access";
import { DAILY_LIMIT_CHOICES } from "../minutes";

// Lesson minutes (supabase/migrations/20261113_lesson_minutes.sql): how many
// minutes a student has left today, and the admin's minute counter. The
// database counts and enforces the limit; these actions only read it, or
// (admins) change it.

export interface LessonAllowance {
  /** False for teachers and admins, who preview lessons without a limit */
  limited: boolean;
  dailySeconds: number;
  remainingSeconds: number;
}

/** The signed-in user's lesson minutes for today; null when unknown (the lesson then runs as before) */
export const getLessonAllowance = async (): Promise<LessonAllowance | null> => {
  const { userId } = await auth();
  if (!userId) return null;
  const supabase = createSupabaseClient();
  const { data, error } = await supabase.rpc("my_lesson_allowance");
  const row = Array.isArray(data) ? data[0] : null;
  if (error || !row) {
    if (error) console.warn("lesson allowance not read (is 20261113_lesson_minutes.sql run?)", error.message);
    return null;
  }
  return {
    limited: !!row.limited,
    dailySeconds: Number(row.daily_seconds) || 0,
    remainingSeconds: Math.max(0, Number(row.remaining_seconds) || 0),
  };
};

export interface MinutesDay {
  /** yyyy-mm-dd, Budapest time */
  day: string;
  minutes: number;
  costUsd: number;
  /** Minutes of calls started outside the app (no student) */
  unlinkedMinutes: number;
  calls: number;
}

export interface AdminMinutes {
  days: MinutesDay[];
  dailyLimit: number;
}

/** Daily totals for the last 30 days and the current limit; never per student */
export const getAdminMinutes = async (): Promise<AdminMinutes | null> => {
  await requireAdmin();
  const supabase = createSupabaseClient();
  const [{ data, error }, { data: limit }] = await Promise.all([
    supabase.rpc("admin_lesson_minutes"),
    supabase.rpc("admin_daily_minutes"),
  ]);
  if (error || !Array.isArray(data)) return null;
  return {
    days: data.map((row) => ({
      day: String(row.day),
      minutes: Math.round((Number(row.seconds) || 0) / 60),
      costUsd: Number(row.cost_usd) || 0,
      unlinkedMinutes: Math.round((Number(row.unlinked_seconds) || 0) / 60),
      calls: Number(row.calls) || 0,
    })),
    dailyLimit: Number(limit) || 30,
  };
};

/** The admin changes the daily limit; the database writes it to the admin log */
export const setDailyMinutes = async (minutes: number) => {
  await requireAdmin();
  if (!(DAILY_LIMIT_CHOICES as readonly number[]).includes(minutes)) throw new Error("Invalid limit");
  const supabase = createSupabaseClient();
  const { data, error } = await supabase.rpc("set_daily_minutes", { p_minutes: minutes });
  if (error || data !== "ok") throw new Error("Limit not saved");
  revalidatePath("/", "layout");
  return minutes;
};
