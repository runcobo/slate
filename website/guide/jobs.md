---
description: Write a job class — its arguments, its settings, what it knows about itself, and what happens when you rename it.
---

# Jobs

A job is a class with a `perform` method:

```crystal [src/jobs/resize_photo_job.cr]
class ResizePhotoJob < Slate::Job
  queue :media
  retry 5

  def perform(photo_id : Int64, width : Int32 = 800)
    # load the photo, resize it, save it
  end
end
```

Slate gives the class methods to [enqueue](/guide/enqueueing) it with the same arguments. You never build a hash or parse one.

## Arguments

Each needs a type, since the compiler checks every call. They're stored as JSON, so the type must convert to and from it: numbers, strings, booleans, arrays, and your own types with `JSON::Serializable`.

**Pass an id, not the record.** The job may run minutes later, and by then a copy of the data is out of date. Load it in `perform`, and expect that it may be gone.

`perform` can't have splats or a block, and there can be only one.

### Change them later

Jobs already in the queue keep the arguments they were stored with. So when you deploy a new version:

- **Adding** a parameter is safe if it has a default.
- **Removing** one is safe. Its stored value is ignored.
- **Renaming** one, or changing its type, breaks the waiting jobs. They fail without a retry, because trying again wouldn't help. Add the new one with a default, and remove the old one in a later version.

## Settings

| | | Default |
| --- | --- | --- |
| `queue :media` | Which [queue](/guide/queues) it goes to | `default` |
| `priority 5` | Order within the queue. Lower runs first | `0` |
| `retry 5` | How often to [try again](/guide/retries) | `3` |
| `retry_on`, `discard_on` | [Other rules](/guide/retries#rules-for-certain-errors) for certain errors | |
| `unique` | Only [one at a time](/guide/unique) | |
| `job_name "..."` | The name it's stored under | The class name |

To share settings, put them in an abstract class and inherit from that:

```crystal
abstract class MediaJob < Slate::Job
  queue :media
  retry 10
end

class ResizeVideoJob < MediaJob
  def perform(video_id : Int64)
  end
end
```

## What a job knows

| In `perform` | |
| --- | --- |
| `attempt` | 1 on the first run, 2 on the first retry |
| `job_id` | Its id in the table |
| `queue_name` | The queue it came from |
| `enqueued_at` | When it was enqueued |
| `context` | [Values from the request](/guide/context) that enqueued it |

## Rename a class

A stored job finds its class by name. If you rename `ReceiptJob` while some are waiting, they fail with `Slate::UnknownJobError`. Keep the old name in the table:

```crystal
class SendReceiptJob < Slate::Job
  job_name "ReceiptJob"

  def perform(order_id : Int64)
  end
end
```

That's also why a job class can't be `private`.

Next, [enqueue one](/guide/enqueueing).
