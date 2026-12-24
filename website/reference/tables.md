---
description: The tables Slate creates, what's in their columns, and the states of a job.
---

# Tables

| | |
| --- | --- |
| `slate_jobs` | A row for each job |
| `slate_processes` | The workers that are running |
| `slate_recurring_tasks` | When each recurring job last ran |
| `slate_batches` | A row for each batch |

They're created by four [migrations](/guide/installation#create-the-tables). A released migration never changes; new versions add new ones.

## The states of a job

| `status` | |
| --- | --- |
| `scheduled` | Waits for its time, or for a retry |
| `ready` | Waits for a worker |
| `running` | A worker has it |
| `finished` | Done |
| `failed` | Raised on its last run |
| `discarded` | Given up, by `discard_on` or by hand |

## `slate_jobs`

| | |
| --- | --- |
| `id` | |
| `job_name` | The class, or its [`job_name`](/guide/jobs#rename-a-class) |
| `queue`, `priority` | |
| `arguments` | As JSON |
| `status` | See above |
| `run_at` | Not before this time |
| `attempts`, `max_attempts` | Runs so far, and at most |
| `claimed_by`, `claimed_at` | The process that has it, and since when |
| `error_class`, `error_message` | The last error. The message is cut at 2,000 characters |
| `finished_at` | When it finished, failed or was discarded |
| `unique_key` | For [unique jobs](/guide/unique) |
| `batch_id` | For jobs in a [batch](/guide/batches) |
| `context` | [Values from the request](/guide/context), as JSON |
| `created_at`, `updated_at` | |

You may read them however you like. To change something, prefer the [commands](/guide/command-line). They also wake the workers and leave running jobs alone.

Arguments and error messages can contain personal data. Remember them when someone asks you to delete theirs.

## Other databases

There's one set of tables for each engine. On MySQL the JSON columns and indexes differ in type, but the names are the same.
