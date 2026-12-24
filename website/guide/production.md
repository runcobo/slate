---
description: Write jobs that survive a crash, run and update workers, and know what to watch.
---

# Production

## A job can run twice {#a-job-can-run-twice}

If a worker crashes after sending an email, but before noting that it did, the job runs again. Every queue has this gap. So write jobs that do no harm the second time:

- **Check first.** Has the receipt been sent already?
- **Let the database decide.** `UPDATE orders SET status = 'paid' WHERE id = 1 AND status = 'pending'` changes something once.
- **Give the other side a key.** Many payment APIs take an idempotency key. Use an id that stays the same between runs, such as `job_id`.

## Long jobs {#long-jobs}

**Set timeouts** on HTTP clients and whatever else a job waits for. Slate has none of its own, since Crystal can't stop a fiber from outside. A job that hangs keeps its place until the worker restarts.

**Take breaks while computing.** Fibers take turns only when they wait for something. A loop that computes for minutes stops all other jobs, and even the signal that the worker is alive. After five minutes, another worker takes it for dead and runs its jobs again. Call `Fiber.yield` now and then:

```crystal
numbers.each_slice(1000) do |slice|
  slice.each { |number| crunch(number) }
  Fiber.yield
end
```

**Split them.** A hundred jobs of a minute each are easier to restart than one of two hours. A [batch](/guide/batches) keeps them together.

## Keep the worker running

Use whatever runs your web server, such as systemd:

```ini [/etc/systemd/system/shop-worker.service]
[Service]
ExecStart=/srv/shop/bin/worker
EnvironmentFile=/srv/shop/env
Restart=always
TimeoutStopSec=40

[Install]
WantedBy=multi-user.target
```

`TimeoutStopSec` is longer than Slate's `shutdown_timeout` of 30 seconds, so running jobs get their time.

## Deploy

1. Run the migrations, including [Slate's new ones](/guide/installation#update-slate).
2. Restart the web server and the workers.

For a moment, old and new versions run together. An old worker can't run a job class it doesn't have, and the job fails. When you add one, restart the workers first. And be careful when you [change arguments](/guide/jobs#change-them-later).

## What to watch

| | Means |
| --- | --- |
| Jobs with the status `failed` | Something is broken. Tell someone from [`on_failed`](/guide/dependencies#hooks) |
| The oldest `ready` job gets older | Too few workers, or none |
| No recent `last_heartbeat_at` in `slate_processes` | No worker is running |

```sql
SELECT queue, min(run_at) AS waiting_since, count(*) FROM slate_jobs
WHERE status = 'ready' GROUP BY queue;
```

Each line of the log has `job_id`, `job_name` and `attempt`, next to messages such as `queue_job_finished` with its `duration_ms`.

## Size of the table

Finished jobs are deleted after an hour, and failed ones after a week, so it stays small by itself. The workers do it. You don't need a cleanup job.
