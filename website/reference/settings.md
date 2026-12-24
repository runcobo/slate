---
description: Every setting of a worker, with its default and the environment variables that override it.
---

# Settings

All are arguments of `Slate.run` and `Slate.runner`.

| | Default | |
| --- | --- | --- |
| `worker:` | `Slate::Worker.new` | Your [hooks and dependencies](/guide/dependencies) |
| `concurrency:` | `5` | How many jobs run at once |
| `queues:` | `[:*]` | [Which queues](/guide/queues), and in what order |
| `listen_url:` | `nil` | PostgreSQL only: [start jobs at once](/guide/workers#start-jobs-at-once) |
| `poll_interval:` | `1.second` | How often to look for jobs |
| `shutdown_timeout:` | `30.seconds` | How long running jobs get when the worker stops |
| `heartbeat_interval:` | `30.seconds` | How often a worker reports that it's alive |
| `dead_after:` | `5.minutes` | When a silent worker counts as dead |
| `retain_finished:` | `1.hour` | How long finished jobs are kept |
| `retain_failed:` | `7.days` | How long failed and discarded jobs and finished batches are kept |
| `trap_signals:` | `true` | Stop on `SIGTERM` and `SIGINT` |

`dead_after` should be several times `heartbeat_interval`, or a short hiccup makes a worker look dead and its jobs run twice.

## In the block

| | |
| --- | --- |
| `setup.group name, concurrency:, queues:` | [A limit of its own](/guide/queues#groups) for some queues |
| `setup.recurring name, job, every:` | [On a schedule](/guide/recurring) |
| `setup.recurring name, job, cron:, timezone:` | |

`recurring` also takes `args:`, `queue:` and `priority:`.

## Environment variables

They win over the arguments, so you can change a worker without building it again.

| | |
| --- | --- |
| `SLATE_CONCURRENCY` | `20` |
| `SLATE_QUEUES` | `urgent,default,*` for an order, `urgent:6,default:1` for weights |
| `SLATE_POLL_INTERVAL` | Seconds, such as `0.2` |
| `SLATE_RECURRING` | `false` turns recurring jobs off in this process |

The first two are about the main queues. Groups keep what's in the code.

## A runner of your own

`Slate.runner` takes the same arguments and returns without starting:

| | |
| --- | --- |
| `run` | Start, wait for a signal or `stop`, shut down |
| `start` | Start and return |
| `stop` | Make `run` return |
| `shutdown` | Wait for running jobs, put the rest back |
