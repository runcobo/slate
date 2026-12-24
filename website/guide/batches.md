---
description: Track a group of jobs, show its progress, and run another job when they're all done or one has failed.
---

# Batches

Split a big task into many jobs, and run something when they're done:

```crystal
class ImportRowJob < Slate::Job
  def perform(row_id : Int64)
  end
end

class ImportDoneJob < Slate::Job
  def perform(import_id : Int64)
  end
end

class ImportFailedJob < Slate::Job
  def perform(import_id : Int64)
  end
end

batch = Slate::Batch.create(db, description: "Import 7",
  on_success: ImportDoneJob.prepare(import_id: 7),
  on_death: ImportFailedJob.set(queue: :urgent).prepare(import_id: 7)) do |batch|
  (1_i64..500_i64).each { |id| ImportRowJob.set(batch: batch).enqueue(db, row_id: id) }
end
```

Add jobs with `set(batch: batch)`. `prepare` is like `enqueue`, but only describes a job for later.

## Callbacks

| | Runs |
| --- | --- |
| `on_success` | When all jobs have finished without a failure |
| `on_complete` | When all jobs have ended, however they did |
| `on_death` | Once, as soon as the first job fails for good or is discarded |

They're ordinary jobs, with retries and a queue. Each is enqueued once, however many workers you run, and up to a second after the last job ends.

They can't run too early. Until the block returns, the batch is open, even if its first jobs have already finished.

## Progress

```crystal
progress = batch.progress(db)
progress.finished   # 380
progress.pending    # 120
progress.failed     # 0
progress.total      # 500
progress.done?      # false
```

To ask later, keep the id: `Slate::Batch.progress(db, batch.id)`.

## In a transaction

Pass `tx` to `create` and to each `enqueue`, and the whole batch is saved, or nothing:

```crystal
db.transaction do |tx|
  Slate::Batch.create(tx, on_success: ImportDoneJob.prepare(import_id: 8)) do |batch|
    ImportRowJob.set(batch: batch).enqueue(tx, row_id: 1)
  end
end
```

Without one, an error in the block leaves an open batch. The jobs added so far run, but the callbacks never do.

## Failed jobs

If you retry a failed job before the batch ends, its new result counts. Once the batch has ended, its callbacks don't run again.

Jobs of an unfinished batch aren't deleted, and the dashboard won't delete them either. Finished batches go after a week.
