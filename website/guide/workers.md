---
description: Run workers — how many jobs at once, how to start jobs immediately on PostgreSQL, how to stop, and how to run inside your web server.
---

# Workers

A worker is a program that calls `Slate.run`. It stays there until it's told to stop.

```crystal [src/worker.cr]
require "./app"

Log.setup_from_env(default_level: :info)

DB.open(ENV["DATABASE_URL"]) do |db|
  next Slate::Admin.new(db).run(ARGV) unless ARGV.empty?

  Slate.run(db, concurrency: 10, queues: [:urgent, :default, :*])
end
```

The line with `ARGV` turns `bin/worker status` and [other commands](/guide/command-line) into questions about the queue.

`Slate.run` needs a database, not a single connection, because jobs run side by side. It also takes crsql's `Queries`, if they were opened on a database.

## How many at once

`concurrency` is the number of jobs that run at the same time, each in its own fiber. The default is 5.

Fibers suit jobs that wait, for a mail server or an API. For those, 20 or 50 is fine. Jobs that compute don't get faster with more fibers. Start more processes for them, on as many machines as you like.

Mind the connections: every running job may use one from the pool.

## Start jobs at once {#start-jobs-at-once}

Workers look for jobs once a second. On PostgreSQL, they can be told right away:

```crystal
Slate.run(db, listen_url: ENV["DATABASE_URL"])
```

This opens one more connection, which waits for `NOTIFY`. The job starts as soon as the transaction commits. If you use PgBouncer in transaction mode, give `listen_url` a direct address.

On other databases, set `poll_interval: 200.milliseconds` if a second is too long.

## Stop

On `SIGTERM` or `SIGINT`, a worker takes no new jobs and gives the running ones 30 seconds. What's still going after that is put back for another worker, and that run doesn't count as an attempt. Give your process manager more time than `shutdown_timeout` before it kills the process.

If a job holds something, such as a row it marked as taken, let go of it in `on_interrupted`:

```crystal
class TranscodeJob < Slate::Job
  @video_id : Int64? = nil

  def perform(video_id : Int64)
    @video_id = video_id
    # mark the video as taken, then work on it
  end

  def on_interrupted : Nil
    # mark the video as free
  end
end
```

`perform` may still be running at that moment.

## If a worker dies

A worker reports every 30 seconds that it's alive. If nothing is heard for 5 minutes, another worker puts its jobs back in the queue. That run does count as an attempt, so a job that kills its worker doesn't do so forever.

## Inside your web server

A small app can do without a second process:

```crystal
queue = Slate.runner(db, concurrency: 3, trap_signals: false)
queue.start
begin
  server.listen
ensure
  queue.shutdown
end
```

`trap_signals: false` leaves signals to the server. Remember that a busy job then takes time from your requests.
