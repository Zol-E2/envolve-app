"use client";

import { useEffect } from "react";
import { useLocale, useTranslations } from "next-intl";
import { Moon, Volume2 } from "lucide-react";
import { Link } from "@/i18n/navigation";
import { speak, stopSpeaking, useCanSpeak } from "@/lib/onboarding/speech";
import { DAILY_LIMIT_SPEECH, joinForSpeech } from "@/lib/onboarding/speechText.mjs";
import { useComfort } from "./ComfortProvider";

/**
 * Today's lesson minutes are used up (20261113_lesson_minutes.sql). Praise,
 * not a warning: the child has done a lot today and can go on tomorrow.
 * Read aloud by itself when "Read tips aloud" is on.
 */
const DailyLimitNotice = () => {
  const t = useTranslations("CourseSession.dailyLimit");
  const locale = useLocale();
  const canRead = useCanSpeak(locale);
  const { settings: comfort } = useComfort();
  // Keys come from a plain JS list shared with the recording script
  const text = t as unknown as (key: string) => string;
  const read = (auto: boolean) => speak(joinForSpeech(DAILY_LIMIT_SPEECH.map((key) => text(key))), locale, { auto });

  useEffect(() => {
    if (comfort.autoRead && canRead) read(true);
    return () => stopSpeaking();
    // Once, when the notice appears or the setting changes
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [comfort.autoRead, canRead]);

  return (
    <section className="lesson-outcome" data-kind="limit" role="status" aria-live="polite" data-tour="lesson-limit">
      <Moon className="size-8 shrink-0" aria-hidden />
      <div className="flex min-w-0 flex-col gap-2">
        <h2 className="text-xl font-bold">{t("title")}</h2>
        <p className="text-lg">{t("text")}</p>
        <div className="flex flex-wrap gap-2">
          {canRead && (
            <button type="button" className="btn-outline text-base" onClick={() => read(false)}>
              <Volume2 className="size-5" aria-hidden />
              {t("readAloud")}
            </button>
          )}
          <Link href="/" className="btn-primary text-base">
            {t("home")}
          </Link>
        </div>
      </div>
    </section>
  );
};

export default DailyLimitNotice;
