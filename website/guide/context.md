---
description: Carry the request's id, the user's language or a tenant from the request to the job it enqueued.
---

# Request Context

A job runs later, somewhere else. It doesn't know which request enqueued it, or in which language the user reads. Slate can store a few such values with each job.

## The request ID

This one works by itself. If `Log.context` has a `request_id` when you enqueue, the job's log lines have it too:

```crystal
Log.with_context(request_id: "req-42") do
  GreetJob.enqueue(db, name: "Ada")
end
```

So a search for one id finds the request and everything it set in motion, including jobs enqueued by other jobs. [Runcobo](https://runcobo.github.io/runcobo/guide/logging) sets a `request_id` for every request.

## Your own values

Say once how to read a value, when your program starts:

```crystal
Slate.capture_context { |context| context["locale"] = Current.locale }
```

The block runs at every enqueue. The job reads the values back:

```crystal
class GreetJob < Slate::Job
  def perform(name : String)
    puts context["locale"]?   # String | Nil
  end
end
```

To set it up for every job, use [`around_perform`](/guide/dependencies#hooks):

```crystal
class LocaleWorker < Slate::Worker
  def around_perform(job : Slate::Job, & : -> Nil) : Nil
    Current.with_locale(job.context["locale"]? || "en") { yield }
  end
end
```

## Keep it small

Values are strings, stored with every job. An id, a locale or a tenant is right. What a job needs to do its work belongs in its [arguments](/guide/jobs#arguments), where the compiler checks it.
