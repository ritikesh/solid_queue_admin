# solid_queue_admin

An admin for [Solid Queue](https://github.com/rails/solid_queue): see jobs by status, find out why
they failed, retry or discard them in bulk, pause queues, check on processes and run recurring tasks.

It comes in three layers, and you can use any of them:

- **A Ruby API** of query and action methods that return plain, documented `Data` values. Build your
  own pages on it (ERB, Hotwire, Inertia, React) without the bundled UI.
- **JSON endpoints** for every read and action, served by a mountable Rack app.
- **A built-in dashboard** served by the same app: server-rendered HTML, one CSS file and a little
  vanilla JS. There is no build step, no CDN and no asset pipeline. It has light and dark themes and
  works without JavaScript.

The only runtime dependencies are `solid_queue` (>= 1.1) and `rack`. It is a plain Rack app, like
`Sidekiq::Web`, not a Rails engine.

| Failed jobs by error | A failed job |
| --- | --- |
| ![Failed jobs grouped by error class](docs/screenshots/failed-by-error-light.png) | ![A failed job with its backtrace](docs/screenshots/job-dark.png) |
| ![Queues](docs/screenshots/queues-dark.png) | ![Processes](docs/screenshots/processes-light.png) |

More in [docs/screenshots](docs/screenshots).

## Contents

- [Install](#install)
- [Mount](#mount)
- [Authentication](#authentication)
- [Configure](#configure)
- [Ruby API](#ruby-api)
- [JSON API](#json-api)
- [Security](#security)
- [How it reads Solid Queue](#how-it-reads-solid-queue)
- [Development](#development)

## Install

```ruby
# Gemfile
gem "solid_queue_admin"
```

Requires Ruby 3.2 or newer and Solid Queue 1.1 or newer. Works on PostgreSQL, MySQL/Trilogy and SQLite.

## Mount

In Rails:

```ruby
# config/routes.rb
require "solid_queue_admin/app"

Rails.application.routes.draw do
  mount SolidQueueAdmin::App, at: "/jobs"
end
```

In any Rack app:

```ruby
# config.ru
require "solid_queue_admin/app"

map("/jobs") { run SolidQueueAdmin::App }
```

`require "solid_queue_admin"` alone loads only the Ruby API; `solid_queue_admin/app` adds the Rack app.

**Nothing is served until you configure `authorize`** (see [Authentication](#authentication)). Until
then every request gets a 403.

## Authentication

solid_queue_admin doesn't sign anyone in. Your app already knows who its people are, so the gem
asks it, through one hook: `authorize`, a callable given the `Rack::Request` that returns true to
let the request in. Every page, JSON endpoint and action goes through it; nothing is served
without it. Pick whichever fits your app.

**Your app has a sign-in.** Read it in `authorize`, the way your app reads it elsewhere:

```ruby
# config/initializers/solid_queue_admin.rb

# Devise, or anything else on Warden
SolidQueueAdmin.config.authorize = ->(request) { request.env["warden"]&.user&.admin? }

# Rails 8's authentication generator (a signed session_id cookie)
SolidQueueAdmin.config.authorize = lambda do |request|
  id = ActionDispatch::Request.new(request.env).cookie_jar.signed[:session_id]
  Session.find_by(id: id)&.user&.admin?
end
```

**Or guard the mount with your routes**, and let `authorize` allow what gets through:

```ruby
# config/routes.rb
authenticate :user, ->(user) { user.admin? } do   # Devise; or any `constraints` block
  mount SolidQueueAdmin::App, at: "/jobs"
end

# config/initializers/solid_queue_admin.rb
SolidQueueAdmin.config.authorize = ->(_request) { true }
```

**Your app has no sign-in.** Use `SolidQueueAdmin.basic_auth`, one username and password that the
browser asks for:

```ruby
# config/initializers/solid_queue_admin.rb
SolidQueueAdmin.config.authorize = SolidQueueAdmin.basic_auth("admin", ENV.fetch("JOBS_PASSWORD"))
```

A request without them gets a 401 with a `WWW-Authenticate` challenge, so the browser shows its
sign-in prompt; JSON clients send an `Authorization: Basic` header. Both are compared in constant
time, and a blank username or password is refused at boot. Serve it over HTTPS only, since Basic
sends the password with every request, and keep the password out of your code (an environment
variable or Rails credentials). `realm:` names the prompt (default "Solid Queue"). Once given, the
browser sends them with every request, as it does cookies; a page on another site posting with them
is refused by the `Sec-Fetch-Site` and `Origin` checks (see [Security](#security)).

**API clients** that authenticate with a header (a token, say) can be let in by `authorize` too:
they send no cookies, so they need no CSRF token (see [Security](#security)).

Whoever `authorize` lets in may use every page and every action. To let some people only look,
refuse their actions in `authorize`, which are the requests that aren't GETs:
`->(request) { (user = request.env["warden"]&.user) && (request.get? || user.admin?) }`. The
dashboard still shows them the action buttons, which then answer 403; `read_only` hides them, for
everyone.

## Configure

```ruby
# config/initializers/solid_queue_admin.rb
SolidQueueAdmin.configure do |config|
  # Who may use the dashboard and the JSON API. Required: the default refuses everyone.
  config.authorize = ->(request) { request.env["warden"]&.user&.admin? }

  # Called after every successful action, with what was acted on. Use it to audit.
  config.on_action = ->(actor, action, details) do
    AuditLog.create!(actor: actor.respond_to?(:env) ? actor.env["warden"]&.user : actor, action: action, details: details)
  end

  config.read_only = false     # true: no actions anywhere, and the dashboard hides their controls
  config.max_bulk = 1_000      # the most jobs one bulk action (ids or "all matching") acts on
  config.batch_size = 100      # jobs per database batch inside a bulk action
  config.per_page = 25         # default page size
  config.max_per_page = 100    # largest page size a request may ask for
  config.ui = true             # false: serve only the JSON API under /api
  config.frame_ancestors = "'none'"  # CSP frame-ancestors; see Security
  config.allowed_origins = []  # extra origins accepted on POSTs, e.g. behind a proxy
  config.title = "Solid Queue" # the dashboard's title
  config.refresh_interval = 5  # seconds between auto-refreshes, when turned on in the dashboard
end
```

### `authorize`

`->(request) { true | false }`, given the `Rack::Request`, or `SolidQueueAdmin.basic_auth(...)`.
Refused requests get a 403 (a 401 with a challenge for `basic_auth`), as JSON under `/api` and as a
short HTML page elsewhere. With no `authorize` configured, everything is refused. See
[Authentication](#authentication) for the ways to set it.

### `on_action`

`->(actor, action, details) { }` runs after every successful action, once per action, whether it
came from the dashboard, the JSON API or the Ruby API: they all go through the same code. From the
Rack app `actor` is the `Rack::Request`; from the Ruby API it is the `actor:` you pass (nil if you
don't). `action` is one of `:retry`, `:discard`, `:pause`, `:resume`, `:run_now`, `:clear`.
`details` is a Hash:

| action | details |
| --- | --- |
| `:retry`, `:discard` | `status:`, `count:`, `job_ids:`, `remaining:`, and `filter:` (the filter's set attributes) when it acted on all matching jobs |
| `:pause`, `:resume` | `queue:`, `count: 0`, `job_ids: []`, `remaining: false` |
| `:run_now` | `task:`, `active_job_id:`, `count: 1`, `job_ids: [id]`, `remaining: false` |
| `:clear` | `finished_before:`, `class_name:`, `count:`, `job_ids: []`, `remaining: false` |

An exception raised by the hook propagates: the action has already happened, but the caller sees the error.

### `read_only`

Every action raises `SolidQueueAdmin::ReadOnlyError` (403 over HTTP) and the dashboard shows no
action controls.

## Ruby API

Everything is on the `SolidQueueAdmin` module. Reads return the values below; actions return an
`ActionResult`. Every value is an immutable `Data` object with `to_h`, `as_json` and `to_json`:
in JSON, times are ISO 8601 strings in UTC with milliseconds (`"2026-01-31T09:30:00.000Z"`),
symbols are strings and nested values are objects. Attribute names are the JSON keys, and they are
stable: new attributes may be added, existing ones won't change meaning within a major version.

### Statuses

A job is in exactly one status. Each is read from the table Solid Queue keeps it in:

| status | Solid Queue table | meaning |
| --- | --- | --- |
| `:failed` | `solid_queue_failed_executions` | raised after its retries ran out |
| `:in_progress` | `solid_queue_claimed_executions` | claimed by a worker, running now |
| `:blocked` | `solid_queue_blocked_executions` | waiting for a concurrency limit |
| `:scheduled` | `solid_queue_scheduled_executions` | due at a later time |
| `:ready` | `solid_queue_ready_executions` | waiting for a worker |
| `:finished` | `solid_queue_jobs` where `finished_at` is set | ran successfully (kept while `preserve_finished_jobs` is on) |

### Filters

Methods that take `filter:` accept a Hash (string or symbol keys) or a `SolidQueueAdmin::Filter`.
Blank values are ignored; unknown keys are ignored.

| key | applies to | matches |
| --- | --- | --- |
| `class_name` | all | the job class, exactly |
| `queue_name` | all | the queue, exactly |
| `error_class` | `:failed` | the exception class, exactly |
| `error_message` | `:failed` | text contained in the error message, ignoring case |
| `process_id` | `:in_progress` | the process holding the job |
| `enqueued_from`, `enqueued_to` | all | the job's `created_at` |
| `scheduled_from`, `scheduled_to` | all | the job's `scheduled_at` |
| `finished_from`, `finished_to` | `:finished` | the job's `finished_at` |

Ranges are inclusive. Times are `Time` objects or strings (`"2026-01-31T09:30"`, ISO 8601 with or
without an offset; without one they are UTC). An invalid value raises `SolidQueueAdmin::InvalidRequest`.
`Filter#to_params` returns the set attributes as strings, for links.

### Pagination

Lists are newest first (highest id first) and keyset-paginated, so a page costs the same however
deep it is. `per_page:` defaults to `config.per_page` and is capped at `config.max_per_page`.

```ruby
page = SolidQueueAdmin.jobs(:failed, per_page: 50)
older = SolidQueueAdmin.jobs(:failed, per_page: 50, before: page.next_cursor) if page.next_cursor
newer = SolidQueueAdmin.jobs(:failed, per_page: 50, after: older.prev_cursor) if older&.prev_cursor
```

**`Page`**: `items` (Array), `next_cursor` (Integer or nil: pass as `before:` for older items),
`prev_cursor` (Integer or nil: pass as `after:` for newer items), `per_page` (Integer). Also
`each`, `empty?` and `size`.

### Reads

#### `SolidQueueAdmin.jobs(status, filter: nil, before: nil, after: nil, per_page: nil)` → `Page` of `Job`

**`Job`**

| attribute | type | notes |
| --- | --- | --- |
| `id` | Integer | Solid Queue's job id |
| `active_job_id` | String | Active Job's `job_id` |
| `class_name` | String | |
| `queue_name` | String | |
| `priority` | Integer | lower runs first |
| `status` | Symbol | see Statuses; nil if the job is in no execution table |
| `arguments` | Array | Active Job's serialized arguments (`_aj_*` markers included) |
| `concurrency_key` | String or nil | |
| `batch_id` | Integer or nil | nil when batches aren't migrated |
| `enqueued_at` | Time | the job's `created_at` |
| `scheduled_at` | Time or nil | |
| `finished_at` | Time or nil | |
| `status_since` | Time or nil | when it entered its status: failed, claimed, blocked, scheduled or ready at; finished at |
| `error_class` | String or nil | failed only |
| `error_message` | String or nil | failed only |
| `process_id` | Integer or nil | in progress only |
| `blocked_until` | Time or nil | blocked only: when the concurrency lock expires |

`failed?` and `finished?` are shorthands. Lists read the error's class and message, never the backtrace.

#### `SolidQueueAdmin.job(id)` → `JobDetail`

Raises `SolidQueueAdmin::NotFound`.

| attribute | type | notes |
| --- | --- | --- |
| `job` | `Job` | |
| `serialized` | Hash | the whole serialized Active Job (`job_class`, `arguments`, `executions`, `locale`, ...) |
| `executions` | Integer or nil | how many times Active Job has run it |
| `exception_executions` | Hash | retries per exception, as Active Job counts them |
| `error` | `ErrorInfo` or nil | failed only: `exception_class`, `message`, `backtrace` (Array of String) |
| `process` | `ProcessInfo` or nil | in progress only: the process running it |
| `recurring_task_key` | String or nil | the recurring task that enqueued it |
| `attempts` | Array of `Job` | every Solid Queue job with the same `active_job_id`, oldest first (Active Job retries enqueue a new one), up to 50; empty when there is only this one |

#### `SolidQueueAdmin.counts` → `Counts`

`failed`, `in_progress`, `blocked`, `scheduled`, `ready`, `finished` (Integers). `counts[:failed]` works too.

#### `SolidQueueAdmin.error_groups(filter: nil)` → Array of `ErrorGroup`

Failed jobs grouped by exception class, largest group first, at most 200 groups. Takes the same
filter keys as failed jobs (the dashboard offers job class, queue, message and enqueued time).

`error_class` (String or nil), `count` (Integer), `latest_at` (Time: the latest failure),
`latest_job_id` (Integer), `latest_message` (String or nil).

#### `SolidQueueAdmin.queues` → Array of `QueueInfo`, by name

`name`, `size` (ready jobs), `paused` (Boolean, also `paused?`), `latency` (Integer seconds: the
age of the oldest ready job, 0 when none), `oldest_enqueued_at` (Time or nil). Paused queues with no
jobs are included.

#### `SolidQueueAdmin.processes` → Array of `ProcessInfo`

`id`, `kind` ("Supervisor", "Worker", "Dispatcher", "Scheduler"), `name`, `hostname`, `pid`,
`supervisor_id`, `metadata` (Hash: queues, thread pool size, polling interval...), `last_heartbeat_at`,
`created_at`, `alive` (Boolean, also `alive?`: the heartbeat is newer than
`SolidQueue.process_alive_threshold`), `claimed_count` (jobs it holds now).

#### `SolidQueueAdmin.recurring_tasks` → Array of `RecurringTaskInfo`, by key

`key`, `class_name`, `command`, `schedule`, `queue_name`, `priority`, `arguments` (Array),
`description`, `static` (Boolean: from configuration rather than created at runtime),
`last_enqueued_at` (Time or nil), `next_time` (Time or nil).

#### `SolidQueueAdmin.batches_supported?` → Boolean

True when the installed Solid Queue has batches and their migration has run.

#### `SolidQueueAdmin.batches(status: nil, before: nil, after: nil, per_page: nil)` → `Page` of `BatchInfo`

`status:` is nil (all), `:pending`, `:enqueued`, `:completed` or `:failed`. Raises
`SolidQueueAdmin::Unsupported` without batch support.

**`BatchInfo`**: `id`, `active_job_batch_id`, `description`, `status` (Symbol, as above),
`total_jobs`, `pending_jobs`, `completed_jobs`, `failed_jobs` (Integers), `progress` (Float, 0-100),
`metadata` (Hash), `enqueued_at`, `finished_at`, `failed_at`, `created_at`.

#### `SolidQueueAdmin.batch(id, before: nil, after: nil, per_page: nil)` → `BatchDetail`

`batch` (`BatchInfo`) and `jobs` (`Page` of `Job`, each with its own status). Raises `NotFound` or `Unsupported`.

### Actions

Each action takes `actor:` (anything; passed to `on_action`), raises `ReadOnlyError` in read-only
mode, and returns an **`ActionResult`**: `action` (Symbol), `count` (Integer), `job_ids` (Array of
Integer: the jobs acted on), `remaining` (Boolean, also `remaining?`: a bulk action stopped at
`max_bulk` with more jobs matching; run it again to continue), `details` (Hash, as in `on_action`).

| method | does |
| --- | --- |
| `retry_job(id, actor: nil)` | retries one failed job: its execution counters reset and it is dispatched again. `InvalidRequest` (code `:not_failed`) if it hasn't failed, `NotFound` if it doesn't exist |
| `retry_jobs(ids: nil, filter: nil, actor: nil)` | retries failed jobs by id (others are skipped), or every failed job matching `filter` (`{}` means all). Give one of the two |
| `discard_job(id, actor: nil)` | deletes a failed, blocked, scheduled or ready job. Jobs in progress can't be discarded (code `:in_progress`); finished jobs are cleared instead (code `:finished`) |
| `discard_jobs(status:, ids: nil, filter: nil, actor: nil)` | discards jobs in one status (`:failed`, `:blocked`, `:scheduled`, `:ready`) by id or by filter |
| `pause_queue(name, actor: nil)` | workers stop picking up the queue's jobs |
| `resume_queue(name, actor: nil)` | |
| `run_recurring_task(key, actor: nil)` | enqueues the task's job now, outside its schedule (recorded like a scheduled run). The job class must be loadable in the process that calls it |
| `clear_finished(finished_before: nil, older_than: nil, class_name: nil, actor: nil)` | deletes finished jobs that finished before a time, or `older_than` seconds ago (default: `SolidQueue.clear_finished_jobs_after`), optionally of one class, with Solid Queue's `clear_finished_in_batches`. `clear_finished_supported?` says whether the installed version has it |

Bulk actions act on at most `config.max_bulk` jobs, `config.batch_size` at a time, oldest id first,
through Solid Queue's own `FailedExecution.retry_all` and `discard_all_from_jobs`. Bulk retries
don't reset execution counters (Solid Queue's `retry_all` doesn't); `retry_job` does.

### Errors

All errors are `SolidQueueAdmin::Error` subclasses with a `code` Symbol:
`NotFound` (`:not_found`), `ReadOnlyError` (`:read_only`), `Unsupported` (`:unsupported`) and
`InvalidRequest` (`:invalid`, `:no_selection`, `:not_failed`, `:in_progress`, `:finished`).
`Error` itself is raised with `:not_enqueued` when a recurring task can't be enqueued.

## JSON API

Every endpoint is under `/api` of the mount point and needs `authorize`. Responses are JSON with
the shapes above; lists are `{ "items": [...] }` or a Page
(`{ "items", "next_cursor", "prev_cursor", "per_page" }`). Errors are
`{ "error": "<code>", "message": "..." }` with status 403 (refused, read-only, CSRF), 404, 405 or 422.

| method | path | params | returns |
| --- | --- | --- | --- |
| GET | `/api` | | `{ "counts": Counts }` |
| GET | `/api/counts` | | `Counts` |
| GET | `/api/csrf` | | `{ "token": "..." }` (null without a session) |
| GET | `/api/jobs/:status` | filter keys, `before`, `after`, `per_page` | Page of `Job` |
| GET | `/api/jobs/:id` | | `JobDetail` |
| GET | `/api/errors` | filter keys | `{ "items": [ErrorGroup] }` |
| GET | `/api/queues` | | `{ "items": [QueueInfo] }` |
| GET | `/api/processes` | | `{ "items": [ProcessInfo] }` |
| GET | `/api/recurring_tasks` | | `{ "items": [RecurringTaskInfo] }` |
| GET | `/api/batches` | `status`, `before`, `after`, `per_page` | Page of `BatchInfo` (422 without batch support) |
| GET | `/api/batches/:id` | `before`, `after`, `per_page` | `BatchDetail` |
| POST | `/api/jobs/:id/retry` | | `ActionResult` |
| POST | `/api/jobs/:id/discard` | | `ActionResult` |
| POST | `/api/jobs/retry` | `ids` (Array), or `all=1` with filter keys | `ActionResult` |
| POST | `/api/jobs/discard` | `status`, and `ids` or `all=1` with filter keys | `ActionResult` |
| POST | `/api/queues/:name/pause` | | `ActionResult` |
| POST | `/api/queues/:name/resume` | | `ActionResult` |
| POST | `/api/recurring_tasks/:key/run` | | `ActionResult` |
| POST | `/api/finished/clear` | `older_than` (seconds) or `finished_before`, `class_name` | `ActionResult` |

`:status` is `failed`, `in_progress`, `blocked`, `scheduled`, `ready` or `finished`. Queue names and
task keys in paths are percent-encoded. POST bodies may be form-encoded or JSON
(`Content-Type: application/json`, up to 1 MB); filter keys may also be nested under `filter`.

```sh
curl -X POST https://example.com/jobs/api/jobs/retry \
  -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"all": "1", "error_class": "Net::ReadTimeout"}'
```

## Security

- **Closed by default.** No `authorize`, no access.
- **CSRF.** Every POST is checked three ways:
  1. a browser's `Sec-Fetch-Site` must be `same-origin` (or `none`); `cross-site` and `same-site` are refused;
  2. a browser's `Origin` must be the request's own origin or one of `config.allowed_origins`;
  3. when the request carries cookies and there is a session in `env["rack.session"]`, the
     session's token must come back as the `_csrf` parameter or the `X-CSRF-Token` header.

  The dashboard's forms include the token. **Mounted in Rails**, the app shares the Rails session
  (cookie store or any other), keeps its own token in it under `solid_queue_admin.csrf_token`, and
  checks it itself: Rails' `protect_from_forgery` doesn't run for mounted Rack apps, and doesn't need
  to. JSON clients that use the session cookie read the token from `GET /api/csrf`. Clients that
  authenticate with a header and send no cookies (checked in `authorize`) need no token: a browser
  can't forge such a request. Without any session middleware (a bare Rack app), the Fetch Metadata
  and Origin checks still apply.
- **Escaping.** All output is HTML-escaped by default; the templates opt out only for markup the
  app builds itself.
- **Content-Security-Policy** on every page: `default-src 'none'; script-src 'self'; style-src 'self';
  img-src 'self' data:; connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'`.
  There is no inline script or style; the JS and CSS are files the app serves itself.
- **Framing.** `config.frame_ancestors` sets CSP `frame-ancestors`: `"'none'"` (default, also
  `X-Frame-Options: DENY`), `"'self'"` (also `SAMEORIGIN`) or your own sources, e.g.
  `"https://admin.example.com"` (no `X-Frame-Options`).
- **SQL.** Queries are built with Active Record and Arel; every user value is a bound parameter.
  The only SQL text is constant: the JSON functions that read errors, `COUNT(*)` and `MAX(id)`.
- Responses are `Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and
  `Referrer-Policy: same-origin`. Redirects after actions only go to paths inside the mount.

## How it reads Solid Queue

- A status is read from its execution table, joined to `solid_queue_jobs` only when a filter needs
  one of its columns. It never scans the jobs table to find a status; finished jobs use
  `finished_at`.
- Lists page by job id, newest first, reading `per_page + 1` ids from an index.
- Solid Queue stores a failed job's error as JSON text in `solid_queue_failed_executions.error`.
  Grouping and filtering by error read it with the database's JSON functions, through one
  adapter-aware method (`SolidQueueAdmin::ErrorSql`): `CAST(error AS json) ->> 'exception_class'` on
  PostgreSQL, `JSON_UNQUOTE(JSON_EXTRACT(error, '$.exception_class'))` on MySQL, MariaDB and Trilogy,
  `json_extract(error, '$.exception_class')` on SQLite. Message search is `LOWER(...) LIKE ?`, so it
  can't use an index; filter by class or queue as well on very large failure tables.
- Counts are one `COUNT(*)` per execution table, and one on `finished_at` for finished jobs.

## Development

```sh
bundle install
bundle exec rake          # tests and RuboCop
bin/demo                  # the dashboard with sample data at http://127.0.0.1:9292/jobs
bin/screenshots           # with bin/demo running: docs/screenshots, light and dark (needs Chrome)
SOLID_QUEUE_ADMIN_RELOAD=1 bin/demo   # re-read templates and assets on every request
```

The suite runs inside a minimal Rails app on Solid Queue's own schema, on SQLite in memory unless
`DATABASE_URL` names another database. `SOLID_QUEUE_VERSION` picks a Solid Queue version:

```sh
DATABASE_URL=postgres://postgres:postgres@localhost/solid_queue_admin_test bundle exec rake test
DATABASE_URL="trilogy://root@127.0.0.1/solid_queue_admin_test?ssl=false" bundle exec rake test
SOLID_QUEUE_VERSION="~> 1.1.0" bundle update solid_queue && bundle exec rake test
```

CI (`.github/workflows/ci.yml`) runs RuboCop, and the tests on Ruby 3.2 to 4.0 with SQLite,
PostgreSQL and MySQL, and on the oldest Solid Queue the gemspec allows.

### Releasing

1. Set the version in `lib/solid_queue_admin/version.rb` and give it a section in `CHANGELOG.md`,
   then merge to `main`.
2. Run the **Release** workflow on `main` from the repository's Actions tab. It runs CI, then
   `rake release`: it tags `vX.Y.Z` and pushes the gem to RubyGems.org through
   [trusted publishing](https://guides.rubygems.org/trusted-publishing/), so no API key is stored
   on GitHub. It refuses a version without a changelog section.

## License

MIT. See [LICENSE.txt](LICENSE.txt).

The dashboard's icons are [Lucide](https://lucide.dev)'s, under the ISC license, some of them
derived from [Feather](https://feathericons.com) under the MIT license. Both notices are in
[LICENSE-lucide.txt](LICENSE-lucide.txt), which the gem ships with them.
