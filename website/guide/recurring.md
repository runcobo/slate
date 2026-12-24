---
description: Run jobs every few minutes or by a cron expression in any time zone, once however many workers you have.
---

# Recurring Jobs

Add them where the worker starts:

```crystal [src/worker.cr]
Slate.run(db) do |setup|
  setup.recurring "refresh_stats", RefreshStatsJob, every: 10.minutes
  setup.recurring "daily_digest", SendDigestJob, cron: "0 8 * * *", timezone: "Asia/Tokyo",
    args: {channel: "email"}
end
```

Each has a name, which must be unique, and a job. `args` are checked against `perform` when you compile. `queue:` and `priority:` override the job's own.

You can run as many workers as you like with the same schedule. Each run is enqueued once.

## `every`

Runs at round times, not counted from when the worker started. `every: 30.minutes` is always at :00 and :30 UTC, so a restart doesn't shift it. The shortest interval is a second.

## `cron`

Five fields: minute, hour, day of the month, month, day of the week.

| | |
| --- | --- |
| `0 8 * * *` | Every day at 8:00 |
| `*/15 * * * *` | Every 15 minutes |
| `0 9 * * mon-fri` | On weekdays at 9:00 |
| `0 0 1 * *` | On the first of each month |
| `30 6 1,15 * *` | On the 1st and 15th at 6:30 |
| `0 12 1 jan *` | On January 1 at noon |

Months and days can be numbers or names such as `jan` and `mon`. Sunday is `0` or `7`. If you restrict both the day of the month and the day of the week, either one is enough, as in classic cron.

Times are in UTC unless you set `timezone`. The server needs time zone data for that, which small container images often leave out: on Alpine, install `tzdata`.

## Good to know

- **Missed runs are skipped.** If no worker was running at 8:00, the digest waits until tomorrow.
- **Runs can overlap.** If a job takes longer than its interval, the next one starts anyway. Make it [unique](/guide/unique), and it won't.
- **To turn them off** in one process, set `SLATE_RECURRING=false`.

`bin/worker status` and the [dashboard](/guide/dashboard) show when each last ran.
