---
description: Mount the dashboard in your web server, protect it, and see, retry or delete jobs in the browser.
---

# Dashboard

<div class="dashboard-shot">
<img class="for-light" src="/dashboard-light.png" alt="The Slate dashboard: counts of finished, failed and waiting jobs, a live chart, the last seven days, queues and processes" width="1800" height="1125">
<img class="for-dark" src="/dashboard-dark.png" alt="The Slate dashboard in dark colors" width="1800" height="1125">
</div>

`Slate::Web` shows what's waiting, running and failing. It's an `HTTP::Handler`, so it fits into any Crystal web server:

```crystal
require "http/server"
require "slate/web"

dashboard = Slate::Web.new(db, path: "/jobs",
  username: ENV["SLATE_WEB_USER"], password: ENV["SLATE_WEB_PASSWORD"])

server = HTTP::Server.new([dashboard]) do |context|
  context.response.print "Your app"
end
```

Requests outside `/jobs` go on to the next handler. It reads the tables, so it doesn't need to run where the worker does.

## Who may see it

Jobs contain your users' data, so the dashboard is closed until you open it. With neither a password nor a block, every page answers `403`.

**A username and password** use the browser's own sign-in. The password travels with each request, so serve the site over HTTPS.

**A block** lets your app decide. It gets the request's context:

```crystal
Slate::Web.new(db, path: "/jobs") { |context| admin?(context.request) }
```

Buttons work only from the dashboard's own pages. A `POST` from another site is refused.

## What's in it

| | |
| --- | --- |
| **Dashboard** | Counts, a live chart, the last seven days |
| **Busy** | Worker processes and what they're running |
| **Queues** | What's waiting in each, and for how long |
| **Retries**, **Scheduled** | Jobs that run later. Run them now, or discard them |
| **Dead** | Failed and discarded jobs, with their errors. Retry or delete them |
| **Recurring**, **Batches** | When each last ran, and how far each is |

You can search the lists by class, queue, error, argument or id, and act on several jobs at once.

If **latency** keeps growing, jobs arrive faster than they're done. Raise the concurrency or start another worker.

## Settings

| | Default | |
| --- | --- | --- |
| `path:` | `/jobs` | Where it lives |
| `refresh:` | `5.seconds` | How often it updates. `nil` for never. Each viewer can change it |
| `location:` | The server's time zone | For the times shown |

The history counts jobs that are still in the table. Finished ones are deleted after an hour, so for a full week, set [`retain_finished: 7.days`](/reference/settings).
