"use client";

import { useState } from "react";
import { useTranslations } from "next-intl";
import { CircleCheck } from "lucide-react";
import { useRouter } from "@/i18n/navigation";
import { DAILY_LIMIT_CHOICES } from "@/lib/minutes";
import { setDailyMinutes } from "@/lib/actions/minutes.actions";
import AppSelect from "@/components/ui/AppSelect";

/** The daily lesson minutes per student; each change goes into the admin log */
const DailyLimitForm = ({ current }: { current: number }) => {
  const t = useTranslations("AdminMinutes");
  const router = useRouter();
  const [value, setValue] = useState(String(current));
  const [state, setState] = useState<"idle" | "busy" | "saved" | "error">("idle");
  const options = [...new Set([...DAILY_LIMIT_CHOICES, current])].sort((a, b) => a - b);

  const save = async () => {
    setState("busy");
    try {
      await setDailyMinutes(Number(value));
      setState("saved");
      router.refresh();
    } catch {
      setState("error");
    }
  };

  return (
    <div className="flex flex-wrap items-center gap-3 border-t border-border pt-4" data-tour="admin-minutes-limit">
      <label htmlFor="daily-limit" className="text-lg font-bold">
        {t("limitLabel")}
      </label>
      <AppSelect
        id="daily-limit"
        size="sm"
        className="w-auto min-w-36"
        value={value}
        onValueChange={(next) => {
          setValue(next);
          setState("idle");
        }}
        options={options.map((minutes) => ({ value: String(minutes), label: t("limitOption", { minutes }) }))}
      />
      <button
        type="button"
        className="btn-primary min-h-11 px-4 text-base"
        onClick={save}
        disabled={state === "busy" || Number(value) === current}
      >
        {t("save")}
      </button>
      <span className="text-base text-muted-foreground" role="status" aria-live="polite">
        {state === "saved" ? (
          <span className="flex items-center gap-1 text-ok">
            <CircleCheck className="size-5" aria-hidden />
            {t("saved")}
          </span>
        ) : state === "error" ? (
          <span className="text-destructive">{t("saveError")}</span>
        ) : (
          t("limitHint")
        )}
      </span>
    </div>
  );
};

export default DailyLimitForm;
