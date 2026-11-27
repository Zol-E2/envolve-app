/**
 * Lesson minutes (20261113_lesson_minutes.sql), shared by server and client.
 */

/** The daily limits an admin can pick; the database allows 5 to 120 */
export const DAILY_LIMIT_CHOICES = [15, 20, 30, 45, 60] as const;

/** Below this many seconds left today, a new lesson does not start */
export const MIN_LESSON_SECONDS = 60;
