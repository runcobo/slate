---
description: Look at the queue and fix it from a terminal, with your own worker program or plain SQL.
---

# Command Line

Your worker answers questions if it passes its arguments on:

```crystal [src/worker.cr]
DB.open(ENV["DATABASE_URL"]) do |db|
  next Slate::Admin.new(db).run(ARGV) unless ARGV.empty?

  Slate.run(db)
end
```

The tool is then always where the worker is, with the same database.

## Look

```sh
bin/worker status               # jobs per queue, processes, recurring jobs
bin/worker failed --limit 50    # failed and discarded jobs, newest first
bin/worker batches              # batches and their progress
```

```text
QUEUE    SCHEDULED  READY  RUNNING  FAILED  DISCARDED  FINISHED
default  1          0      2        0       0          118
mail     4          0      0        1       0          960
```

## Fix

```sh
bin/worker retry 42 43          # run failed or discarded jobs again
bin/worker retry --all
bin/worker discard 44           # give up on scheduled or ready jobs
bin/worker delete 45            # delete failed or discarded jobs
bin/worker delete --all
bin/worker prune --older-than 7d
```

A retried job starts again with its first attempt. `prune` deletes finished, failed and discarded jobs and finished batches. It takes days, hours or minutes: `7d`, `12h`, `30m`.

`bin/worker help` lists them all.

## With SQL

The tables are ordinary. For anything else, ask them:

```sql
-- What fails most?
SELECT job_name, error_class, count(*) FROM slate_jobs
WHERE status = 'failed' GROUP BY job_name, error_class ORDER BY count(*) DESC;

-- What's been running the longest?
SELECT id, job_name, claimed_at FROM slate_jobs
WHERE status = 'running' ORDER BY claimed_at LIMIT 10;
```

[Tables](/reference/tables) describes the columns.
