---
description: Run Slate's tests on all three databases, and find your way around the code.
---

# Contributing

```sh
git clone https://github.com/runcobo/slate.git
cd slate
shards install
crystal spec
```

That runs the tests on SQLite, in a file under `tmp/`. For the others, give the address of a database made for this. **The tests drop and create Slate's tables in it.**

```sh
DATABASE_URL=postgres://localhost/slate_test crystal spec
DATABASE_URL=mysql://root@localhost/slate_test crystal spec
```

Run all three when you change SQL. Before you commit, format the code:

```sh
crystal tool format src spec
```

## In GitHub Actions

Pull requests run the tests on SQLite, PostgreSQL 16 and MySQL 8.4. Every Monday they run again on `main`, with the latest Crystal.

## How it's built

| In `src/slate/` | |
| --- | --- |
| `job.cr` | `Slate::Job`, and the macros that turn `perform` into `enqueue` |
| `enqueue.cr` | Stores a job |
| `runner.cr` | The worker: claims and runs jobs, and does the upkeep |
| `config.cr`, `schedule.cr` | Queues, groups, `every` and `cron` |
| `store.cr` | All SQL, for each engine |
| `sql/`, `migrations.cr` | The tables |
| `batch.cr`, `context.cr`, `worker.cr` | Batches, context and hooks |
| `admin.cr`, `web.cr`, `web/` | The commands and the dashboard |
| `testing.cr` | Helpers for specs |

A released migration must not change. To alter a table, add the next step for all three engines.

## This site

```sh
cd website
npm ci
npm run docs:dev
```
