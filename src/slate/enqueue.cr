module Slate
  # Enqueue options collected by `Job.set`.
  struct Options
    getter wait : Time::Span?
    getter at : Time?
    getter queue : String?
    getter priority : Int32?
    getter unique : Bool?
    getter batch_id : Int64?

    def initialize(@wait : Time::Span? = nil, @at : Time? = nil, @queue : String? = nil, @priority : Int32? = nil,
                   @unique : Bool? = nil, @batch_id : Int64? = nil)
    end

    # Later values replace earlier ones; nil keeps the earlier value.
    def merge(*, wait : Time::Span? = nil, at : Time? = nil, queue : String | Symbol | Nil = nil,
              priority : Int32? = nil, unique : Bool? = nil, batch_id : Int64? = nil) : Options
      Options.new(wait || @wait, at || @at, queue.try(&.to_s) || @queue, priority || @priority,
        unique.nil? ? @unique : unique, batch_id || @batch_id)
    end
  end

  # A stored job. `duplicate?` is true when a unique job with the same key was already
  # waiting or running: nothing was stored and the fields describe that job.
  record Enqueued, id : Int64, job_name : String, queue : String, run_at : Time, duplicate : Bool = false do
    def duplicate? : Bool
      duplicate
    end
  end

  # Longest unique key; MySQL indexes it as VARCHAR(255).
  MAX_UNIQUE_KEY = 255

  # :nodoc:
  record Recorded, job_name : String, queue : String, arguments : String, run_at : Time

  # :nodoc:
  class_property recorder : Array(Recorded)? = nil

  # Stores a job on what the caller passes (a database, connection, transaction or crsql
  # `Queries`): inside a transaction the job is stored, or not, together with the
  # caller's other writes. A unique job whose key is taken by a job not yet finished is
  # not stored; the result points at that job.
  def self.enqueue(source, job_class : Job.class, arguments : String, options : Options) : Enqueued
    raise ArgumentError.new("Give wait or at, not both") if options.wait && options.at
    e = executor(source)
    store = Store.for(e)
    now = Time.utc
    run_at = options.at || (options.wait.try { |wait| now + wait }) || now
    status = run_at > now ? "scheduled" : "ready"
    queue = options.queue || job_class.queue_name
    job_name = job_class.job_name
    unique_key = options.unique == false ? nil : job_class.__unique_key(arguments)
    if unique_key && unique_key.size > MAX_UNIQUE_KEY
      raise ArgumentError.new("#{job_name}: unique key is longer than #{MAX_UNIQUE_KEY} characters")
    end
    context = Slate.current_context
    3.times do
      inserted = store.enqueue(e, job_name, queue, (options.priority || job_class.priority).to_i64, arguments, status,
        run_at, job_class.max_attempts.to_i64, unique_key, options.batch_id, now, context)
      if inserted
        # PostgreSQL wakes listening workers; the notice is delivered when the transaction commits.
        store.notify(e, queue) if status == "ready"
        recorder.try &.<<(Recorded.new(job_name, queue, arguments, run_at))
        return Enqueued.new(inserted, job_name, queue, run_at)
      end
      # The insert was skipped for the key; the job holding it may finish meanwhile.
      if existing = store.find_unique(e, job_name, unique_key.not_nil!)
        return Enqueued.new(existing[0], job_name, existing[1], existing[2], duplicate: true)
      end
    end
    raise "#{job_name}: could not store the unique job #{unique_key}"
  end

  # A new job of the class stored under `job_name`, or nil for an unknown name.
  def self.instantiate(job_name : String) : Job?
    {% begin %}
      case job_name
      {% for job in Job.all_subclasses.reject(&.abstract?) %}
      when {{job}}.job_name then {{job}}.new
      {% end %}
      else
        nil
      end
    {% end %}
  end
end
