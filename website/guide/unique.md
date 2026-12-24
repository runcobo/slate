---
description: Keep at most one job per key waiting or running, so ten requests for the same work do it once.
---

# Unique Jobs

Ten people like a post in a second. You want to recount the likes once, not ten times:

```crystal
class RecountLikesJob < Slate::Job
  unique

  def perform(post_id : Int64)
  end
end

RecountLikesJob.enqueue(db, post_id: 1).duplicate?   # => false
RecountLikesJob.enqueue(db, post_id: 1).duplicate?   # => true
RecountLikesJob.enqueue(db, post_id: 2).duplicate?   # => false
```

While a job with the same arguments is scheduled, ready or running, another isn't stored. You get the existing one back. That's not an error, so a transaction around it goes on.

## Choose the key

By default all arguments count. Name the ones that matter:

```crystal
class RefreshProfileJob < Slate::Job
  unique key: ->(user_id : Int64) { "user:#{user_id}" }

  def perform(user_id : Int64, reason : String)
  end
end
```

The block takes any of `perform`'s parameters, with the same names and types. A key can have up to 255 characters, and each job class has its own.

## When it's free again

As soon as the job has finished, failed or been discarded. Between retries it's still taken.

A job that's already **running** counts too. If a like arrives while the recount is halfway, it isn't counted, and no new job is stored. If that matters, let the job look for changes at the end, or enqueue with `unique: false`:

```crystal
RecountLikesJob.set(unique: false).enqueue(db, post_id: 1)
```

## It's not a lock

It keeps duplicates out of the queue. After a crash, [a job can still run twice](/guide/production#a-job-can-run-twice).
