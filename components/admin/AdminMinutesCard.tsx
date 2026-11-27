import { getFormatter, getTranslations } from "next-intl/server";
import { AudioLines, TriangleAlert } from "lucide-react";
import type { AdminMinutes } from "@/lib/actions/minutes.actions";
import DailyLimitForm from "./DailyLimitForm";

/**
 * Voice lesson minutes on the admin's home page (20261113_lesson_minutes.sql):
 * today, this week, this month, the cost, a 30-day chart, and the daily limit
 * per student. Totals only, never a name or a list of students.
 */
const AdminMinutesCard = async ({ minutes }: { minutes: AdminMinutes | null }) => {
  const [t, format] = await Promise.all([getTranslations("AdminMinutes"), getFormatter()]);

  if (!minutes) {
    return (
      <section className="flex flex-col gap-3" aria-labelledby="minutes-title">
        <h2 id="minutes-title" className="flex items-center gap-2 text-2xl font-bold max-sm:text-xl">
          <AudioLines className="size-6 text-primary" aria-hidden />
          {t("title")}
        </h2>
        <p className="card text-lg text-muted-foreground">{t("unavailable")}</p>
      </section>
    );
  }

  const { days, dailyLimit } = minutes;
  const today = days[days.length - 1];
  // Monday-based week and calendar month, from the Budapest dates the database gives
  const todayDate = new Date(`${today.day}T12:00:00Z`);
  const weekStart = new Date(todayDate);
  weekStart.setUTCDate(todayDate.getUTCDate() - ((todayDate.getUTCDay() + 6) % 7));
  const weekFrom = weekStart.toISOString().slice(0, 10);
  const monthFrom = `${today.day.slice(0, 7)}-01`;
  const sum = (from: string, pick: (d: (typeof days)[number]) => number) =>
    days.filter((d) => d.day >= from).reduce((total, d) => total + pick(d), 0);

  const kpis = [
    { key: "today", value: format.number(today.minutes) },
    { key: "week", value: format.number(sum(weekFrom, (d) => d.minutes)) },
    { key: "month", value: format.number(sum(monthFrom, (d) => d.minutes)) },
    {
      key: "cost",
      value: format.number(sum(monthFrom, (d) => d.costUsd), { style: "currency", currency: "USD", maximumFractionDigits: 2 }),
    },
  ] as const;
  const unlinked = sum(monthFrom, (d) => d.unlinkedMinutes);
  const peak = Math.max(1, ...days.map((d) => d.minutes + d.unlinkedMinutes));

  return (
    <section className="flex flex-col gap-3" aria-labelledby="minutes-title" data-tour="admin-minutes">
      <h2 id="minutes-title" className="flex items-center gap-2 text-2xl font-bold max-sm:text-xl">
        <AudioLines className="size-6 text-primary" aria-hidden />
        {t("title")}
      </h2>
      <div className="card flex flex-col gap-4">
        <dl className="admin-stats">
          {kpis.map((k) => (
            <div key={k.key} className="admin-stat">
              <dt>{t(`kpi.${k.key}`)}</dt>
              <dd>{k.value}</dd>
            </div>
          ))}
        </dl>

        <figure className="flex flex-col gap-2">
          <div className="minutes-chart" role="img" aria-label={t("chartLabel")}>
            {days.map((d, index) => (
              <span
                key={d.day}
                className="minutes-bar"
                data-today={index === days.length - 1 || undefined}
                style={{ height: `${Math.max(2, ((d.minutes + d.unlinkedMinutes) / peak) * 100)}%` }}
                title={t("barTitle", {
                  date: format.dateTime(new Date(`${d.day}T12:00:00Z`), { month: "short", day: "numeric" }),
                  minutes: d.minutes + d.unlinkedMinutes,
                })}
              />
            ))}
          </div>
          <figcaption className="text-base text-muted-foreground">{t("chartCaption")}</figcaption>
        </figure>

        {unlinked > 0 && (
          <p className="stuck-alert" role="status">
            <TriangleAlert className="mt-1 size-6 shrink-0 text-warn" aria-hidden />
            <span>{t("unlinked", { minutes: unlinked })}</span>
          </p>
        )}

        <DailyLimitForm current={dailyLimit} />
      </div>
    </section>
  );
};

export default AdminMinutesCard;
