require "http/server/handler"
require "ecr"
require "html"
require "uri"
require "crypto/subtle"
require "base64"
require "../slate"

module Slate
  # A dashboard for the queue tables, served by any `HTTP::Server` under one path:
  #
  # ```
  # require "slate/web"
  #
  # handlers << Slate::Web.new(db, path: "/jobs", username: ENV["SLATE_WEB_USER"], password: ENV["SLATE_WEB_PASSWORD"])
  # ```
  #
  # It answers 403 until it has a username and password (HTTP Basic) or an `authorize`
  # block, which gets the request's context and returns whether to let it in. Requests
  # outside `path` go to the next handler.
  class Web
    include HTTP::Handler

    PAGE = 50
    NONE = [] of DB::Any
    HOUR = 3600

    record Job, id : Int64, job_name : String, queue : String, status : String, attempts : Int64,
      max_attempts : Int64, run_at : Time, error_class : String?, error_message : String?,
      finished_at : Time?, claimed_by : Int64?

    record Detail, job : Job, priority : Int64, arguments : String, claimed_at : Time?,
      created_at : Time, updated_at : Time, batch_id : Int64?

    # What a list page is filtered by: parts of the job's class, error and arguments, and
    # its queue. Empty strings mean no filter.
    record Filter, job : String, queue : String, error : String, args : String do
      def self.from(params : URI::Params) : Filter
        new(*{"job", "queue", "error", "args"}.map { |key| params[key]?.to_s.strip[0, 200] })
      end

      def any? : Bool
        !(job.empty? && queue.empty? && error.empty? && args.empty?)
      end

      def params : Array({String, String})
        [{"job", job}, {"queue", queue}, {"error", error}, {"args", args}].reject(&.[1].empty?)
      end
    end

    # One page of a list: its jobs, how many jobs match in all, and which page it is.
    record Listing, jobs : Array(Job), total : Int64, page : Int32, pages : Int32 do
      def start : Int64
        (page - 1).to_i64 * PAGE
      end
    end

    record Queue, name : String, ready : Int64, running : Int64, latency : Time::Span?

    record Process, id : Int64, hostname : String, pid : Int64, config : String, heartbeat : Time, running : Int64

    record Batch, id : Int64, description : String?, pending : Int64, finished : Int64, failed : Int64, state : String

    record Totals, finished : Int64, failed : Int64, running : Int64, ready : Int64, retries : Int64,
      scheduled : Int64, dead : Int64 do
      def to_json(json : JSON::Builder) : Nil
        json.object do
          {finished: finished, failed: failed, running: running, ready: ready, retries: retries, scheduled: scheduled, dead: dead}
            .each { |key, value| json.field key, value }
        end
      end
    end

    # Each list page: its title, the rows it shows and what can be done to them.
    LISTS = {
      "retries"   => {"Retries", "status = 'scheduled' AND attempts > 0", %w(run discard)},
      "scheduled" => {"Scheduled", "status = 'scheduled' AND attempts = 0", %w(run discard)},
      "dead"      => {"Dead", "status IN ('failed', 'discarded')", %w(retry delete)},
    }

    # Button labels for the actions, and the ones that ask first.
    LABELS = {"retry" => "Retry", "run" => "Run now", "discard" => "Discard", "delete" => "Delete"}
    ASK    = {"discard" => "Discard", "delete" => "Delete"}

    TABS = [{"", "Dashboard"}, {"busy", "Busy"}, {"queues", "Queues"}, {"retries", "Retries"},
            {"scheduled", "Scheduled"}, {"dead", "Dead"}, {"recurring", "Recurring"}, {"batches", "Batches"}]

    # Stroke icons for the side menu, one per tab.
    ICONS = {
      ""          => %(<rect x="3" y="3" width="7" height="9" rx="1.5"/><rect x="14" y="3" width="7" height="5" rx="1.5"/><rect x="14" y="12" width="7" height="9" rx="1.5"/><rect x="3" y="16" width="7" height="5" rx="1.5"/>),
      "busy"      => %(<path d="M3 12h4l3-8 4 16 3-8h4"/>),
      "queues"    => %(<path d="M8 6h13M8 12h13M8 18h13"/><circle cx="4" cy="6" r="1"/><circle cx="4" cy="12" r="1"/><circle cx="4" cy="18" r="1"/>),
      "retries"   => %(<path d="M3 12a9 9 0 0 1 15.5-6.2L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-15.5 6.2L3 16"/><path d="M3 21v-5h5"/>),
      "scheduled" => %(<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>),
      "dead"      => %(<circle cx="12" cy="12" r="9"/><path d="M12 8v5"/><path d="M12 16h.01"/>),
      "recurring" => %(<path d="M17 2l4 4-4 4"/><path d="M3 11V9a3 3 0 0 1 3-3h15"/><path d="M7 22l-4-4 4-4"/><path d="M21 13v2a3 3 0 0 1-3 3H3"/>),
      "batches"   => %(<path d="M12 3l9 5-9 5-9-5 9-5z"/><path d="M3 13l9 5 9-5"/>),
    }

    @db : DB::Database
    @store : Store
    @admin : Admin
    @path : String
    @authorize : (HTTP::Server::Context -> Bool)?

    # `source` is a database or crsql `Queries` opened on one. `location` sets the time
    # zone of the times shown and of the days in the history chart. `refresh` is how
    # often the dashboard updates by default (nil: not by itself); each viewer can
    # change it on the page.
    def initialize(source, *, path : String = "/jobs", @username : String? = nil, @password : String? = nil,
                   @location : Time::Location = Time::Location.local, @refresh : Time::Span? = 5.seconds,
                   &authorize : HTTP::Server::Context -> Bool)
      @authorize = authorize
      @db = Web.database(source)
      @store = Store.for(@db)
      @admin = Admin.new(@db, IO::Memory.new)
      @path = Web.mount(path)
      check_credentials
    end

    # :ditto:
    def initialize(source, *, path : String = "/jobs", @username : String? = nil, @password : String? = nil,
                   @location : Time::Location = Time::Location.local, @refresh : Time::Span? = 5.seconds)
      @db = Web.database(source)
      @store = Store.for(@db)
      @admin = Admin.new(@db, IO::Memory.new)
      @path = Web.mount(path)
      check_credentials
    end

    protected def self.database(source) : DB::Database
      database = Slate.executor(source)
      raise ArgumentError.new("Slate::Web needs a DB::Database, not one connection") unless database.is_a?(DB::Database)
      database
    end

    protected def self.mount(path : String) : String
      unless path.starts_with?('/') && (path == "/" || !path.ends_with?('/'))
        raise ArgumentError.new("Slate::Web path starts with / and doesn't end with one: #{path}")
      end
      path == "/" ? "" : path
    end

    private def check_credentials : Nil
      user = @username.presence
      pass = @password.presence
      raise ArgumentError.new("Slate::Web needs both a username and a password, or neither") if user.nil? != pass.nil?
      @username = user
      @password = pass
    end

    def call(context : HTTP::Server::Context) : Nil
      request = context.request
      rest = route(request.path) || return call_next(context)
      response = context.response
      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Frame-Options"] = "DENY"
      response.headers["X-Content-Type-Options"] = "nosniff"
      return deny(context) unless allowed?(context)
      if request.method == "POST"
        return refuse(response, 403, "Cross-site request refused") unless same_origin?(request)
        act(context, rest)
      elsif request.method.in?("GET", "HEAD")
        show(context, rest)
      else
        refuse(response, 405, "Method not allowed")
      end
    end

    # The part of the path after the mount point, or nil when the request isn't ours.
    private def route(path : String) : String?
      return path.lchop(@path).lchop('/') if path == @path || path.starts_with?("#{@path}/")
      return "" if @path.empty? && path == "/"
      nil
    end

    private def allowed?(context : HTTP::Server::Context) : Bool
      if authorize = @authorize
        return authorize.call(context)
      end
      username = @username || return false
      password = @password || return false
      header = context.request.headers["Authorization"]? || return false
      return false unless header.starts_with?("Basic ")
      given = Base64.decode_string(header.lchop("Basic ").strip) rescue return false
      user, _, pass = given.partition(':')
      user_ok = Crypto::Subtle.constant_time_compare(user, username)
      pass_ok = Crypto::Subtle.constant_time_compare(pass, password)
      user_ok && pass_ok
    end

    private def deny(context : HTTP::Server::Context) : Nil
      if @authorize.nil? && @username
        context.response.headers["WWW-Authenticate"] = %(Basic realm="Slate", charset="UTF-8")
        refuse(context.response, 401, "Sign in to see the jobs")
      else
        refuse(context.response, 403, @authorize ? "Not allowed" : "Slate::Web needs a username and password or an authorize block")
      end
    end

    # A POST must come from a page with the same host: browsers send Origin on POST, and
    # Referer when they don't.
    private def same_origin?(request : HTTP::Request) : Bool
      host = request.headers["Host"]? || return false
      source = request.headers["Origin"]? || request.headers["Referer"]? || return false
      URI.parse(source).authority == host
    rescue URI::Error
      false
    end

    private def refuse(response : HTTP::Server::Response, status : Int32, message : String) : Nil
      response.status_code = status
      response.content_type = "text/plain; charset=utf-8"
      response.print message
    end

    private def show(context : HTTP::Server::Context, rest : String) : Nil
      params = context.request.query_params
      parts = rest.split('/', remove_empty: true)
      first = parts[0]?
      if parts.empty?
        html(context, "Dashboard", "") { |io, totals| dashboard(io, totals) }
      elsif parts.size == 1 && first == "stats.json"
        stats(context, params["since"]?.try(&.to_i64?))
      elsif parts.size == 1 && first == "tables"
        context.response.content_type = "text/html; charset=utf-8"
        tables(context.response)
      elsif parts.size == 1 && first == "busy"
        html(context, "Busy", "busy") { |io| busy(io) }
      elsif parts.size == 1 && first == "queues"
        html(context, "Queues", "queues") { |io| queues(io) }
      elsif parts.size == 1 && first == "recurring"
        html(context, "Recurring", "recurring") { |io| recurring(io) }
      elsif parts.size == 1 && first == "batches"
        html(context, "Batches", "batches") { |io| batches(io) }
      elsif parts.size == 2 && first == "queues"
        name = URI.decode(parts[1])
        list_page(context, "Queue #{name}", "queues", "queues/#{URI.encode_path_segment(name)}",
          "status = 'ready' AND queue = ?", ([name] of DB::Any), %w(discard), params, fixed_queue: true)
      elsif parts.size == 2 && first == "jobs"
        job(context, parts[1].to_i64?)
      elsif parts.size == 1 && (list = LISTS[parts[0]]?)
        title, where, actions = list
        list_page(context, title, parts[0], parts[0], where, NONE, actions, params, fixed_queue: false)
      else
        refuse(context.response, 404, "Not found")
      end
    end

    private def act(context : HTTP::Server::Context, rest : String) : Nil
      form = read_form(context.request)
      ids = form.fetch_all("id").compact_map(&.to_i64?)
      case rest
      when "jobs/retry"   then @admin.retry_jobs(form["all"]? == "1" ? nil : ids)
      when "jobs/discard" then @admin.discard_jobs(ids)
      when "jobs/run"     then @admin.run_now(ids)
      when "jobs/delete"  then @admin.delete_jobs(form["all"]? == "1" ? nil : ids)
      else                     return refuse(context.response, 404, "Not found")
      end
      back = form["back"]?
      back = url("dead") if rest == "jobs/delete" && back.try(&.starts_with?("#{@path}/jobs/"))
      back = @path.empty? ? "/" : @path unless back && back.starts_with?("#{@path}/") && !back.starts_with?("//") && !back.includes?('\\')
      context.response.status_code = 303
      context.response.headers["Location"] = back
    end

    private def read_form(request : HTTP::Request) : URI::Params
      body = request.body || return URI::Params.new
      URI::Params.parse(IO::Sized.new(body, 64 * 1024).gets_to_end)
    end

    private def list_page(context : HTTP::Server::Context, title : String, tab : String, page : String, where : String,
                          args : Array(DB::Any), actions : Array(String), params : URI::Params, *, fixed_queue : Bool) : Nil
      if (id = params["id"]?.try(&.strip.lchop('#').to_i64?))
        context.response.status_code = 303
        context.response.headers["Location"] = url("jobs/#{id}")
        return
      end
      filter = Filter.from(params)
      filter = filter.copy_with(queue: "") if fixed_queue
      listing = listing(where, args, filter, params["page"]?.try(&.to_i?) || 1)
      queues = fixed_queue ? [] of String : queue_names(where, args)
      back = context.request.resource
      html(context, title, tab) { |io| job_list(io, title, page, listing, actions, filter, queues, back) }
    end

    # ---- data ----

    def totals : Totals
      counts = Hash(String, Int64).new(0_i64)
      @store.all(@db, "SELECT status, count(*) FROM slate_jobs WHERE status IN ('scheduled', 'ready', 'running') GROUP BY status",
        NONE, {String, Int64}).each { |state, count| counts[state] = count }
      retries = @store.all(@db, "SELECT count(*) FROM slate_jobs WHERE status = 'scheduled' AND attempts > 0", NONE, Int64).first
      dead = @store.all(@db, "SELECT count(*) FROM slate_jobs WHERE status IN ('failed', 'discarded')", NONE, Int64).first
      day = Time.utc - 24.hours
      finished, failed = ended_since(day)
      Totals.new(finished, failed, counts["running"], counts["ready"], retries, counts["scheduled"] - retries, dead)
    end

    # Jobs that finished and jobs that failed or were discarded since `time`.
    def ended_since(time : Time) : {Int64, Int64}
      row = @store.all(@db, "SELECT count(CASE WHEN status = 'finished' THEN 1 END), count(CASE WHEN status <> 'finished' THEN 1 END) " \
                            "FROM slate_jobs WHERE status IN ('finished', 'failed', 'discarded') AND finished_at >= ?",
        ([time] of DB::Any), {Int64, Int64}).first
      row
    end

    # Finished and failed counts for each of the last `days` days, oldest first.
    def history(days : Int32 = 7) : Array({Time, Int64, Int64})
      today = Time.local(@location).at_beginning_of_day
      starts = (0...days).map { |index| today - (days - 1 - index).days }
      columns = starts.map_with_index do |_, index|
        "count(CASE WHEN status = 'finished' AND finished_at >= ? AND finished_at < ? THEN 1 END), " \
        "count(CASE WHEN status <> 'finished' AND finished_at >= ? AND finished_at < ? THEN 1 END)"
      end
      args = [] of DB::Any
      starts.each do |start|
        2.times { args << start.to_utc << (start + 1.day).to_utc }
      end
      args << starts.first.to_utc
      sql = "SELECT #{columns.join(", ")} FROM slate_jobs WHERE status IN ('finished', 'failed', 'discarded') AND finished_at >= ?"
      values = @db.query_one(@store.placeholders(sql), args: args) do |rs|
        Array.new(days * 2) { rs.read(Int64) }
      end
      starts.map_with_index { |start, index| {start, values[index * 2], values[index * 2 + 1]} }
    end

    def queue_list : Array(Queue)
      rows = @store.all(@db, "SELECT queue, count(CASE WHEN status = 'ready' THEN 1 END), count(CASE WHEN status = 'running' THEN 1 END) " \
                             "FROM slate_jobs WHERE status IN ('ready', 'running') GROUP BY queue ORDER BY queue",
        NONE, {String, Int64, Int64})
      oldest = {} of String => Time
      @store.all(@db, "SELECT queue, min(run_at) FROM slate_jobs WHERE status = 'ready' GROUP BY queue", NONE, {String, Time})
        .each { |name, time| oldest[name] = time }
      now = Time.utc
      rows.map { |name, ready, running| Queue.new(name, ready, running, oldest[name]?.try { |time| {now - time, Time::Span.zero}.max }) }
    end

    COLUMNS = "id, job_name, queue, status, attempts, max_attempts, run_at, error_class, error_message, finished_at, claimed_by"
    TYPES   = {Int64, String, String, String, Int64, Int64, Time, String?, String?, Time?, Int64?}

    def jobs(where : String, args : Array(DB::Any), before : Int64?) : Array(Job)
      args = args.dup
      if before
        where = "#{where} AND id < ?"
        args << before
      end
      @store.all(@db, "SELECT #{COLUMNS} FROM slate_jobs WHERE #{where} ORDER BY id DESC LIMIT #{PAGE}", args, TYPES)
        .map { |row| Job.new(*row) }
    end

    # Page `page` (from 1) of the jobs matching `where` and `filter`, newest first. A
    # page past the end shows the last one.
    def listing(where : String, args : Array(DB::Any), filter : Filter, page : Int32 = 1) : Listing
      where, args = filtered(where, args, filter)
      total = count(where, args)
      pages = {((total + PAGE - 1) // PAGE).to_i32, 1}.max
      page = page.clamp(1, pages)
      jobs = @store.all(@db, "SELECT #{COLUMNS} FROM slate_jobs WHERE #{where} ORDER BY id DESC LIMIT #{PAGE} OFFSET #{(page - 1) * PAGE}",
        args, TYPES).map { |row| Job.new(*row) }
      Listing.new(jobs, total, page, pages)
    end

    private def filtered(where : String, args : Array(DB::Any), filter : Filter) : {String, Array(DB::Any)}
      args = args.dup
      {
        {filter.job, "LOWER(job_name) LIKE ? ESCAPE '!'"},
        {filter.error, "LOWER(error_message) LIKE ? ESCAPE '!'"},
        {filter.args, "LOWER(arguments) LIKE ? ESCAPE '!'"},
      }.each do |text, condition|
        next if text.empty?
        where = "#{where} AND #{condition}"
        args << "%#{text.downcase.gsub(/[!%_]/) { |char| "!#{char}" }}%"
      end
      unless filter.queue.empty?
        where = "#{where} AND queue = ?"
        args << filter.queue
      end
      {where, args}
    end

    private def count(where : String, args : Array(DB::Any)) : Int64
      @store.all(@db, "SELECT count(*) FROM slate_jobs WHERE #{where}", args, Int64).first
    end

    private def queue_names(where : String, args : Array(DB::Any)) : Array(String)
      @store.all(@db, "SELECT DISTINCT queue FROM slate_jobs WHERE #{where} ORDER BY queue", args, String)
    end

    def detail(id : Int64) : Detail?
      row = @store.one?(@db, "SELECT #{COLUMNS}, priority, arguments, claimed_at, created_at, updated_at, batch_id FROM slate_jobs WHERE id = ?",
        ([id] of DB::Any), {Int64, String, String, String, Int64, Int64, Time, String?, String?, Time?, Int64?, Int64, String, Time?, Time, Time, Int64?})
      row.try do |r|
        Detail.new(Job.new(r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9], r[10]), r[11], r[12], r[13], r[14], r[15], r[16])
      end
    end

    def processes : Array(Process)
      running = Hash(Int64, Int64).new(0_i64)
      @store.all(@db, "SELECT claimed_by, count(*) FROM slate_jobs WHERE status = 'running' AND claimed_by IS NOT NULL GROUP BY claimed_by",
        NONE, {Int64, Int64}).each { |id, count| running[id] = count }
      @store.all(@db, "SELECT id, hostname, pid, config, last_heartbeat_at FROM slate_processes ORDER BY id", NONE,
        {Int64, String, Int64, String, Time}).map { |row| Process.new(row[0], row[1], row[2], row[3], row[4], running[row[0]]) }
    end

    def recurring_tasks : Array({String, Time})
      @store.all(@db, "SELECT name, last_run_at FROM slate_recurring_tasks ORDER BY name", NONE, {String, Time})
    end

    def batch_list : Array(Batch)
      @store.all(@db, <<-SQL, NONE, {Int64, String?, Int64, Int64, Int64, Time?, Time?}).map do |row|
        SELECT batch.id, batch.description,
          count(CASE WHEN job.status IN (#{Store::PENDING}) THEN 1 END),
          count(CASE WHEN job.status = 'finished' THEN 1 END),
          count(CASE WHEN job.status IN ('failed', 'discarded') THEN 1 END),
          batch.sealed_at, batch.finished_at
        FROM slate_batches AS batch LEFT JOIN slate_jobs AS job ON job.batch_id = batch.id
        GROUP BY batch.id, batch.description, batch.sealed_at, batch.finished_at
        ORDER BY batch.id DESC LIMIT #{PAGE}
        SQL
        Batch.new(row[0], row[1], row[2], row[3], row[4], row[6] ? "finished" : row[5] ? "running" : "open")
      end
    end

    # ---- pages ----

    private def stats(context : HTTP::Server::Context, since : Int64?) : Nil
      now = Time.utc
      start = since ? Time.unix_ms(since) : now - 5.seconds
      start = {start, now - 1.hour}.max
      finished, failed = ended_since(start)
      context.response.content_type = "application/json"
      {now: now.to_unix_ms, finished: finished, failed: failed, totals: totals}.to_json(context.response)
    end

    private def job(context : HTTP::Server::Context, id : Int64?) : Nil
      detail = id.try { |value| detail(value) } || return refuse(context.response, 404, "No such job")
      html(context, "Job #{detail.job.id}", "") { |io| job_page(io, detail) }
    end

    # Counts the jobs once per page, for the side menu and the dashboard.
    private def html(context : HTTP::Server::Context, title : String, tab : String, & : IO, Totals ->) : Nil
      totals = self.totals
      body = String.build { |io| yield io, totals }
      context.response.content_type = "text/html; charset=utf-8"
      layout(context.response, title, tab, body, totals)
    end

    # ---- helpers used by the templates ----

    private def h(value) : String
      HTML.escape(value.to_s)
    end

    private def url(part : String = "") : String
      part.empty? ? (@path.empty? ? "/" : @path) : "#{@path}/#{part}"
    end

    # The page numbers to show around `page`: the first, the last, two either side, and
    # nil where numbers are left out.
    private def page_window(page : Int32, pages : Int32) : Array(Int32?)
      shown = ([1, pages] + (page - 2..page + 2).to_a).select { |n| 1 <= n <= pages }.uniq.sort
      window = [] of Int32?
      shown.each_with_index do |n, index|
        window << nil if index > 0 && n - shown[index - 1] > 1
        window << n
      end
      window
    end

    # A list page's address with its filter and one more parameter, such as before=42.
    private def page_url(page : String, filter : Filter, key : String? = nil, value = nil) : String
      pairs = filter.params
      pairs << {key, value.to_s} if key && !(key == "page" && value == 1)
      return url(page) if pairs.empty?
      "#{url(page)}?#{URI::Params.build { |form| pairs.each { |(name, text)| form.add(name, text) } }}"
    end

    private def local(time : Time) : String
      time.in(@location).to_s("%Y-%m-%d %H:%M:%S")
    end

    private def ago(time : Time) : String
      span = Time.utc - time
      future = span < Time::Span.zero
      span = span.abs
      text = if span < 1.minute
               "#{span.total_seconds.to_i}s"
             elsif span < 1.hour
               "#{span.total_minutes.to_i}m"
             elsif span < 1.day
               "#{span.total_hours.to_i}h"
             else
               "#{span.total_days.to_i}d"
             end
      future ? "in #{text}" : "#{text} ago"
    end

    private def duration(span : Time::Span?) : String
      span = span || return "–"
      return "#{span.total_seconds.to_i}s" if span < 1.minute
      return "#{span.total_minutes.to_i}m #{span.seconds}s" if span < 1.hour
      "#{span.total_hours.to_i}h #{span.minutes}m"
    end

    private def number(value : Int64) : String
      value.format
    end

    private def short(text : String?, size : Int32 = 120) : String
      line = (text || "").gsub(/\s+/, " ")
      line.size > size ? "#{line[0, size]}…" : line
    end

    private def pretty_json(text : String) : String
      JSON.parse(text).to_pretty_json
    rescue JSON::ParseException
      text
    end

    private def tab_counts(totals : Totals) : Hash(String, Int64)
      {"busy" => totals.running, "queues" => totals.ready, "retries" => totals.retries, "scheduled" => totals.scheduled, "dead" => totals.dead}
    end

    private def layout(io : IO, title : String, tab : String, body : String, totals : Totals) : Nil
      counts = tab_counts(totals)
      ECR.embed "#{__DIR__}/web/layout.ecr", io
    end

    private def dashboard(io : IO, totals : Totals) : Nil
      refresh = @refresh.try(&.total_seconds.to_i) || 0
      history = self.history
      ECR.embed "#{__DIR__}/web/dashboard.ecr", io
    end

    # The dashboard's tables, which it fetches again at each refresh.
    private def tables(io : IO) : Nil
      queues = queue_list
      processes = self.processes
      dead = jobs(LISTS["dead"][1], NONE, nil).first(5)
      ECR.embed "#{__DIR__}/web/tables.ecr", io
    end

    private def job_list(io : IO, title : String, page : String, listing : Listing, actions : Array(String),
                         filter : Filter, queues : Array(String), back : String) : Nil
      jobs = listing.jobs
      ECR.embed "#{__DIR__}/web/jobs.ecr", io
    end

    private def job_page(io : IO, detail : Detail) : Nil
      job = detail.job
      actions = case job.status
                when "failed", "discarded" then %w(retry delete)
                when "scheduled"           then %w(run discard)
                when "ready"               then %w(discard)
                else                            [] of String
                end
      back = url("jobs/#{job.id}")
      ECR.embed "#{__DIR__}/web/job.ecr", io
    end

    private def busy(io : IO) : Nil
      processes = self.processes
      running = jobs("status = 'running'", NONE, nil)
      ECR.embed "#{__DIR__}/web/busy.ecr", io
    end

    private def queues(io : IO) : Nil
      queues = queue_list
      ECR.embed "#{__DIR__}/web/queues.ecr", io
    end

    private def recurring(io : IO) : Nil
      tasks = recurring_tasks
      ECR.embed "#{__DIR__}/web/recurring.ecr", io
    end

    private def batches(io : IO) : Nil
      batches = batch_list
      ECR.embed "#{__DIR__}/web/batches.ecr", io
    end
  end
end
