# Slate

Background jobs for Crystal: Slate runs jobs in the background from tables in your application's database. There is no Redis or other service to run: a job is a row, enqueued on the same connection or transaction as the rest of your writes, so it is stored only if the transaction commits.

It works on PostgreSQL, MySQL 8 and SQLite. Workers claim jobs with `FOR UPDATE SKIP LOCKED` (SQLite runs one writer at a time and needs no locks), so you can run as many worker processes as you need.

## Set up

Add the shard and the driver your application uses:

```yaml [shard.yml]
dependencies:
  slate:
    github: runcobo/slate
```

Load it after the driver:

```crystal [src/app.cr]
require "pg" # or "mysql" or "sqlite3"
require "slate"
```

The tables come as migrations in [`src/slate/sql`](src/slate/sql), one set per engine, in dbmate's `-- migrate:up` / `-- migrate:down` format:

| Step | What it adds |
| --- | --- |
| `1_create_slate.sql` | The `slate_jobs` and `slate_processes` tables |
| `2_add_slate_unique_and_recurring.sql` | Unique keys and the `slate_recurring_tasks` table |
| `3_add_slate_batches.sql` | The `slate_batches` table |
| `4_add_slate_context.sql` | The jobs' `context` column |

- In a [Runcobo](https://github.com/runcobo/runcobo) project, `bin/cobo add queue` copies the steps the project lacks into `db/migrations` with the current time and writes `src/worker.cr`. Run it again after updating the shard.
- Elsewhere, `Slate::Migrations.install("db/migrations", Slate::Engine::Postgresql)` does the same for the migrations, or copy the files into your migration tool.
- `Slate::Migrations.load(db)` creates the tables directly, for example in a test database.

A released step never changes; new versions only add steps. The queue runs its own SQL through [crystal-db](https://github.com/crystal-lang/crystal-db): nothing is generated in your project.

## Define a job

A job is a class with a `perform` method. Its parameters are the job's arguments: each needs a type that converts to and from JSON, and may have a default.

```crystal [src/jobs/notify_author_job.cr]
class Posts::NotifyAuthorJob < Slate::Job
  queue :mail
  retry 5

  def perform(post_id : Int64, comment_id : Int64, digest : Bool = false)
    # ...
  end
end
```

The class gets `enqueue`, `set`, `enqueue_all` and `perform_now` with the same parameters, checked at compile time: a missing or mistyped argument doesn't compile. A job stored before you added a parameter with a default still runs, with the default.

| Setting | Meaning | Default |
| --- | --- | --- |
| `queue :name` | The queue jobs go to | `default` |
| `priority n` | Lower runs first within a queue | `0` |
| `retry n, backoff: ->(attempt : Int32) { … }` | Retries after an error, and the wait before each | 3, from 15 seconds doubling up to an hour, with jitter |
| `discard_on ErrorClass, …` | Drop the job without retrying | |
| `retry_on ErrorClass, …, attempts: n, wait: span` | Runs in total and wait for these errors, instead of `retry`; `wait` can also be `->(attempt : Int32) { … }` | |
| `retry_on … do \|error, arguments\| … end` | Also runs the block on the job after the last run; the job then ends as `finished` | |
| `job_name "name"` | The name stored with each job | The class name |

Inside `perform`, `attempt` is the run number (1 for the first), and `job_id`, `queue_name` and `enqueued_at` describe the job. `retry_job(wait, reason, cause: error)` ends the run and runs the job again after `wait`, whatever its retry settings; the run still counts toward `attempt`, so check it to stop:

```crystal
def perform(order_id : Int64)
  response = Payments.status(order_id)
  retry_job(30.seconds, "payment pending") if response.pending? && attempt < 20
end
```

When the last run fails, a block given to `retry_on` decides what happens instead of `on_failed`, for example marking a record as failed. It runs on the job, so it can use the job's dependencies and `attempt`, and gets the error and the job's arguments, with the names of `perform`'s parameters:

```crystal
retry_on Upstream::Error, attempts: 3, wait: ->(attempt : Int32) { (attempt ** 4 + 2).seconds } do |error, arguments|
  queries.fail_task(id: arguments.task_id, message: error.message)
end

def perform(task_id : Int64)
end
```

If the block raises, the job fails with the original error and `on_failed` is called.

Jobs are found by the stored name when they run, so renaming a class with jobs still queued needs `job_name "Old::ClassName"`. For the same reason a job class can't be `private`.

::: warning Long computations
Crystal fibers take turns. A job that computes for a long time without IO keeps other fibers, including the worker's heartbeat, from running; another process may then take this one for dead and run its jobs again. Call `Fiber.yield` now and then in such loops. There is no per-job timeout, because a fiber can't be stopped from outside: put timeouts on the HTTP clients and other IO the job does.
:::

## Enqueue

```crystal
Posts::NotifyAuthorJob.enqueue(db, post_id: post.id, comment_id: comment.id)

Posts::NotifyAuthorJob.set(wait: 10.minutes).enqueue(db, post_id: post.id, comment_id: comment.id)
Posts::NotifyAuthorJob.set(at: tomorrow_9am, queue: :digests, priority: -1)
  .enqueue(db, post_id: post.id, comment_id: comment.id, digest: true)

Posts::NotifyAuthorJob.enqueue_all(db) do |bulk|
  comments.each { |comment| bulk.add(post_id: post.id, comment_id: comment.id) }
end
```

The first argument is where to store the job: a `DB::Database`, a `DB::Connection`, a `DB::Transaction`, or [crsql](https://github.com/shootingfly/sqlc-gen-crystal)-generated `Queries` (inside its transaction when it has one). Pass the transaction to make the job part of it:

```crystal
db.transaction do |tx|
  comment_id = tx.connection.scalar("INSERT INTO comments (post_id, body) VALUES ($1, $2) RETURNING id", post.id, body).as(Int64)
  Posts::NotifyAuthorJob.enqueue(tx, post_id: post.id, comment_id: comment_id)
end

queries.transaction do |tx| # crsql
  comment = tx.create_comment(post_id: post.id, body: input.body)
  Posts::NotifyAuthorJob.enqueue(tx, post_id: post.id, comment_id: comment.id)
end
```

If the transaction rolls back, the job is gone too, and a worker can't pick it up before the comment exists. `set` takes `wait`, `at`, `queue` and `priority`; chained calls merge, and the result can be kept and reused. `enqueue` returns the job's id, name, queue and run time.

### Unique jobs

`unique` keeps at most one job per key waiting or running. Enqueueing again while one is scheduled, ready or running stores nothing and returns that job, with `duplicate?` true:

```crystal
class Users::RefreshStatsJob < Slate::Job
  unique key: ->(user_id : Int64) { "user:#{user_id}" }

  def perform(user_id : Int64, reason : String)
  end
end

enqueued = Users::RefreshStatsJob.enqueue(db, user_id: 1, reason: "like")
enqueued.duplicate? # => true when a refresh for user 1 hadn't finished yet
Users::RefreshStatsJob.set(unique: false).enqueue(db, user_id: 1, reason: "admin")
```

The lambda takes some of `perform`'s parameters, with the same names and types; plain `unique` uses all arguments. Keys are at most 255 characters. A duplicate doesn't raise, so the transaction around the enqueue carries on. Once the job finishes (or fails), the key is free again.

### Batches

A batch tracks a group of jobs as a whole and enqueues callback jobs when they end:

```crystal
batch = Slate::Batch.create(db, description: "Import #{import.id}",
  on_success: Imports::FinishedJob.prepare(import_id: import.id),
  on_complete: Imports::ReportJob.prepare(import_id: import.id),
  on_death: Imports::AlertJob.set(queue: :urgent).prepare(import_id: import.id)) do |batch|
  rows.each { |row| Imports::RowJob.set(batch: batch).enqueue(db, row_id: row.id) }
end

batch.progress(db) # => Progress(pending: 120, finished: 380, failed: 0, discarded: 0)
```

- **`on_complete`** runs when no job of the batch is scheduled, ready or running; **`on_success`** too, if every job finished. **`on_death`** runs once, when the first job fails or is discarded, without waiting for the rest.
- `prepare` takes the same parameters as `perform` and stores the job instead of enqueueing it; `set(queue:, priority:)` before it is kept.
- The batch is sealed when the block returns: its callbacks never run before that, even if every job already finished. Pass a transaction to store the batch, its jobs and the seal together; if the block raises outside a transaction, the batch is never sealed.
- Workers check sealed batches every poll, so callbacks run up to a poll interval late, and once however many workers run. Jobs of an unfinished batch are kept past their retention; finished batches are deleted after `retain_failed`.

## Recurring jobs

Add recurring jobs in the block of `Slate.run`:

```crystal [src/worker.cr]
Slate.run(db, worker: Blog::Worker.new) do |setup|
  setup.recurring "refresh_stats", Stats::RefreshJob, every: 10.minutes
  setup.recurring "daily_digest", Digests::SendJob, cron: "0 8 * * *", timezone: "Asia/Shanghai",
    args: {channel: "email"}
end
```

- **`every`** runs at multiples of the interval counted from the Unix epoch, so `every: 30.minutes` runs at :00 and :30 on every worker alike.
- **`cron`** takes five fields (minute, hour, day of month, month, day of week) with `*`, ranges, steps, lists and names such as `mon` or `jan`, read in `timezone` (UTC by default).
- **`args`** are the job's arguments, checked against `perform` at compile time. `queue` and `priority` override the job's.

Each run is enqueued once however many workers run: the worker that moves the task's last run time forward in `slate_recurring_tasks` enqueues it, in the same transaction. Runs missed while no worker was running are skipped. Set `SLATE_RECURRING=false` on processes that shouldn't enqueue them.

## Run workers

A worker is its own entry point. It opens the database and runs jobs until it gets `SIGTERM` or `SIGINT`; with arguments it runs an [admin command](#inspect-the-tables) instead:

```crystal [src/worker.cr]
require "./app"

Log.setup_from_env(default_level: :info)

DB.open(ENV["DATABASE_URL"]) do |db|
  next Slate::Admin.new(db).run(ARGV) unless ARGV.empty?

  Slate.run(db, worker: Blog::Worker.new, concurrency: 10,
    queues: [:critical, :default, :*], listen_url: ENV["DATABASE_URL"]) do |setup|
    setup.group "reports", concurrency: 1, queues: [:reports]
  end
end
```

`Slate.run` needs a `DB::Database` (a pool), or crsql `Queries` opened on one, since it runs jobs on several connections at once. In a Runcobo project, run it locally with `bin/cobo runner src/worker.cr` and list it in `WORKERS` in `deploy/config.sh`.

- **`concurrency`**: how many jobs run at once, each in its own fiber.
- **`queues`**: a list is read in strict order, the first queue with jobs first; `:*` at the end stands for every other queue. A hash such as `{critical: 6, default: 3, low: 1}` picks the order at random by weight for each claim, so busy queues can't starve quiet ones. Default `[:*]`.
- **Groups**: `setup.group` gives queues their own concurrency, for example to run one report at a time without holding up the rest. A queue belongs to one place only.
- **`listen_url`** (PostgreSQL only): one more connection that `LISTEN`s, so new jobs start at once instead of at the next poll.
- **`poll_interval`** (1 second), **`heartbeat_interval`** (30 seconds), **`dead_after`** (5 minutes), **`shutdown_timeout`** (30 seconds), **`retain_finished`** (1 hour), **`retain_failed`** (7 days).

`SLATE_CONCURRENCY`, `SLATE_QUEUES` (`critical,default,*` or `critical:6,default:1`) and `SLATE_POLL_INTERVAL` (seconds) override the main settings without a rebuild; `SLATE_RECURRING=false` turns off recurring jobs in that process.

### What happens to a job

| When | Then |
| --- | --- |
| `perform` returns | `finished`; deleted after `retain_finished` |
| It raises and has retries left | `scheduled` again after the backoff |
| It raises with no retries left | `failed`, and the worker's `on_failed` is called |
| It raises a `discard_on` error | `discarded`, and `on_failed` is called |
| It calls `retry_job` | `scheduled` again after the given wait |
| The worker stops gracefully | Jobs still running after `shutdown_timeout` get `on_interrupted`, then go back to `ready`, without counting the run |
| The worker process dies | After `dead_after` without heartbeats, another worker puts its jobs back to `ready`; one that has used its last run is `failed` instead |

Failed and discarded jobs are deleted after `retain_failed`. Every worker process does this upkeep; it is safe to run more than once.

Jobs run at least once: after a crash, a job that was running runs again. Write jobs so a second run is harmless, for example by checking state before acting or with a conditional update.

## Give jobs dependencies

As actions get theirs from `RouteHandler#build_action`, jobs get theirs from a `Slate::Worker` subclass:

```crystal [src/jobs/worker.cr]
abstract class Blog::Job < Slate::Job
  getter! queries : Store::Queries
  getter! mailer : Mailer

  def inject(@queries : Store::Queries, @mailer : Mailer) : self
    self
  end
end

class Blog::Worker < Slate::Worker
  def initialize(@queries : Store::Queries, @mailer : Mailer)
  end

  def build_job(job : Slate::Job) : Slate::Job
    job.as(Blog::Job).inject(@queries, @mailer)
  end

  def around_perform(job : Slate::Job, & : -> Nil) : Nil
    Log.with_context(job: job.class.job_name) { yield }
  end

  def on_failed(job : Slate::Job?, job_name : String, error : Exception) : Nil
    ErrorTracker.notify(error, job: job_name)
  end

  def on_shutdown : Nil
  end
end
```

- `build_job` runs before each job and returns it ready to run.
- `around_perform` wraps each run; an error raised there counts as the job's, so it can also turn an error into `job.retry_job(...)`.
- `on_failed` runs when a job fails for the last time or is discarded; `job` is nil when no class has the stored name.
- `on_shutdown` runs at shutdown after waiting for running jobs, before the ones still running are put back.

A job that holds something while it runs, such as a row it marked as taken, releases it in `on_interrupted`. The worker calls it on each run still going when `shutdown_timeout` ends, before putting the job back, so the next run can take the row again:

```crystal
class Media::TranscodeJob < Blog::Job
  @video_id : Int64? = nil

  def perform(video_id : Int64)
    @video_id = video_id
    queries.start_transcode(id: video_id)
    # ...
  end

  def on_interrupted : Nil
    @video_id.try { |id| queries.release_transcode(id: id) }
  end
end
```

The run's fiber may still be going while `on_interrupted` runs; errors raised in it are logged and ignored.

## Carry the request's context

A job runs later, in the worker's own fiber, so nothing set while it was enqueued reaches it by itself. Slate stores a small context with each job instead:

- **The request ID comes along on its own.** When `Log.context` has a `request_id` at enqueue, as it does inside a [Runcobo](https://github.com/runcobo/runcobo) request, the job's log lines carry the same `request_id`. A job enqueued by another job passes it on.
- **Add other values with `Slate.capture_context`.** The block runs at each enqueue; the job reads the values back with `context`, typically in `around_perform`:

```crystal [src/jobs/worker.cr]
Slate.capture_context { |context| context["locale"] = I18n.locale }

class Blog::Worker < Slate::Worker
  def around_perform(job : Slate::Job, & : -> Nil) : Nil
    I18n.with_locale(job.context["locale"]? || I18n.default_locale) { yield }
  end
end
```

Values are strings, stored as JSON in `slate_jobs.context`; keep them short, such as an ID or a locale, not a record. Jobs stored before step 4 have an empty context.

## Run inside the web process

For a small app, run the queue in the web process instead of a separate worker. Use `runner` with `trap_signals: false` so the server keeps handling signals, and shut the queue down when the server returns:

```crystal [src/main.cr]
Blog::Store.open(ENV["DATABASE_URL"]) do |store|
  queue = Slate.runner(store, concurrency: 3, trap_signals: false)
  queue.start
  begin
    Runcobo.start(handlers: [
      Runcobo::LogHandler.new,
      Runcobo::ErrorHandler.new,
      Blog::RouteHandler.new(store),
      Runcobo::RouteNotFoundHandler.new,
    ] of HTTP::Handler)
  ensure
    queue.shutdown
  end
end
```

## Test

`require "slate/testing"` in `spec/spec_helper.cr`.

```crystal
it "notifies the author" do
  Slate::Testing.capture do |jobs|
    dispatch("POST", "/posts/1/comments", %({"body":"Hi"}), json_headers)
    jobs.enqueued?(Posts::NotifyAuthorJob.arguments(post_id: 1, comment_id: 1)).should be_true
    jobs.of(Posts::NotifyAuthorJob).map(&.comment_id).should eq([1])
  end
end

it "sends the mail" do
  Posts::NotifyAuthorJob.enqueue(TEST_STORE, post_id: 1, comment_id: 1)
  Slate::Testing.perform_enqueued(TEST_STORE, TEST_WORKER)
  # ...
end
```

- `capture` records the jobs enqueued in its block; they're still stored.
- `perform_enqueued` runs every ready job in the spec's fiber, including jobs they enqueue, and returns how many ran; `include_scheduled: true` also runs jobs scheduled for later, retries included.
- `Job.perform_now(worker, ...)` runs one job without storing it.

## Inspect the tables

`Slate::Admin` covers the usual questions; the worker entry above passes its arguments to it:

```sh
bin/worker status                  # jobs per queue and state, worker processes, recurring jobs
bin/worker failed --limit 50       # latest failed and discarded jobs with their errors
bin/worker retry 42 43             # run failed jobs again from their first attempt (or --all)
bin/worker discard 44              # drop scheduled or ready jobs
bin/worker delete 45               # delete failed or discarded jobs now (or --all)
bin/worker batches                 # latest batches and their progress
bin/worker prune --older-than 7d   # delete ended jobs and batches older than 7 days
```

The tables are ordinary, so plain SQL answers the rest:

```sql
SELECT queue, status, count(*) FROM slate_jobs GROUP BY queue, status;
SELECT job_name, error_class, error_message FROM slate_jobs WHERE status = 'failed' ORDER BY id DESC LIMIT 20;
UPDATE slate_jobs SET status = 'ready', attempts = 0, finished_at = NULL WHERE id = 42;  -- run a failed job again
SELECT hostname, pid, last_heartbeat_at FROM slate_processes;
SELECT name, last_run_at FROM slate_recurring_tasks;
SELECT id, description, sealed_at, failed_at, finished_at FROM slate_batches ORDER BY id DESC LIMIT 20;
```

## Dashboard

`Slate::Web` is a dashboard for the same tables: counts per state, a live chart of finished and failed jobs, the last seven days, queues with their latency, worker processes and what they run, retries, scheduled and dead jobs, recurring jobs and batches. Lists show 50 jobs a page, with page numbers, and can be searched by job class, queue, error message, arguments or job id. Failed jobs can be retried or deleted, and scheduled ones run now or discarded, one at a time or by ticking several rows. The dashboard's queue, process and dead-job tables refresh with its chart. A job that belongs to an unfinished batch is never deleted, so the batch still finishes.

It is an `HTTP::Handler` that answers under one path and passes every other request on, so any `HTTP::Server` can mount it. Require it on its own:

```crystal [src/main.cr]
require "slate/web"

dashboard = Slate::Web.new(store, path: "/jobs",
  username: ENV["SLATE_WEB_USER"], password: ENV["SLATE_WEB_PASSWORD"])
```

In a Runcobo app, add it to the handlers before the route handler:

```crystal [src/main.cr]
Runcobo.start(handlers: [
  Runcobo::LogHandler.new,
  Runcobo::ErrorHandler.new,
  dashboard,
  MyApp::RouteHandler.new(store),
  Runcobo::RouteNotFoundHandler.new,
] of HTTP::Handler)
```

It is closed by default: with no username and password, and no block, every page answers `403`. A username and password ask for HTTP Basic sign-in, so serve the app over HTTPS. To use the application's own sign-in instead, pass a block that gets the request's context and returns whether to let it in:

```crystal
Slate::Web.new(store, path: "/jobs") { |context| admin?(context.request) }
```

Buttons send a `POST`, which is refused unless its `Origin` (or `Referer`) is the page's own host. `location:` sets the time zone for the times shown and for the days in the history chart; it defaults to the process's local zone. `refresh:` is how often the dashboard updates by default (5 seconds; `nil` for not at all), and each viewer can change it on the page. The history counts the jobs still in the table, so it reaches back as far as `prune` keeps them.

## Develop

```sh
shards install
crystal spec                                                    # SQLite in tmp/
DATABASE_URL=postgres://localhost/slate_test crystal spec
DATABASE_URL=mysql://root@localhost/slate_test crystal spec
```

The specs drop and create the queue tables in the given database.

## License

MIT
