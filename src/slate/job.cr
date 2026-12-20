module Slate
  # A background job. Its arguments are the parameters of `perform`: every parameter
  # needs a type that converts to and from JSON, and the class gets `enqueue`, `set`,
  # `enqueue_all` and `perform_now` with the same parameters, checked at compile time.
  #
  # ```
  # class Notes::NotifyLikeJob < Slate::Job
  #   queue :notifications
  #   retry 5
  #
  #   def perform(note_id : Int64, actor_id : Int64, reason : String? = nil)
  #   end
  # end
  #
  # Notes::NotifyLikeJob.enqueue(db, note_id: 1, actor_id: 2)
  # Notes::NotifyLikeJob.set(wait: 10.minutes).enqueue(db, note_id: 1, actor_id: 2)
  # ```
  abstract class Job
    DEFAULT_QUEUE    = "default"
    DEFAULT_PRIORITY = 0
    DEFAULT_RETRIES  = 3
    MAX_BACKOFF      = 1.hour

    # Set by the worker before `perform` runs.
    getter job_id : Int64 = 0_i64
    getter attempt : Int32 = 0
    getter queue_name : String = DEFAULT_QUEUE
    getter enqueued_at : Time = Time::UNIX_EPOCH
    # Values captured when the job was enqueued: `request_id`, and what
    # `Slate.capture_context` adds. Empty for jobs stored before Slate 0.4.
    getter context : Context = Context.new

    # :nodoc:
    def __context(@job_id : Int64, @attempt : Int32, @queue_name : String, @enqueued_at : Time,
                  @context : Context = Context.new) : self
      self
    end

    # :nodoc:
    abstract def __perform(json : String)

    # Ends this run and runs the job again after `wait`, whatever its retry settings.
    # The run still counts toward `attempt`; check it to stop asking:
    # `retry_job(30.seconds, "rate limited") if attempt < 6`.
    def retry_job(wait : Time::Span, reason : String? = nil, *, cause : Exception? = nil) : NoReturn
      raise Slate::RetryJob.new(wait, reason, cause)
    end

    # The name stored with each job and used to find its class when it runs.
    # Override with `job_name "..."` to keep queued jobs running after renaming the class.
    def self.job_name : String
      name
    end

    def self.queue_name : String
      DEFAULT_QUEUE
    end

    def self.priority : Int32
      DEFAULT_PRIORITY
    end

    # Runs at most `retries + 1` times.
    def self.retries : Int32
      DEFAULT_RETRIES
    end

    def self.max_attempts : Int32
      retries + 1
    end

    # Wait before retry number `attempt` (1 for the first retry): 15s doubling each time,
    # at most an hour, with up to 25% random jitter.
    def self.backoff(attempt : Int32) : Time::Span
      base = 15.seconds * (2_i64 ** (attempt - 1).clamp(0, 20))
      base = MAX_BACKOFF if base > MAX_BACKOFF
      base + base * (Random.rand * 0.25)
    end

    # :nodoc:
    # The unique key for stored arguments, or nil for a job that is not unique.
    def self.__unique_key(arguments : String) : String?
      nil
    end

    # :nodoc:
    def self.__discard?(error : Exception) : Bool
      false
    end

    # :nodoc:
    # `{attempts, wait}` for an error matched by `retry_on`, or nil to use `retry`.
    # `attempt` is the run that raised it, 1 for the first.
    def self.__retry_rule(error : Exception, attempt : Int32) : {Int32, Time::Span?}?
      nil
    end

    # :nodoc:
    # Runs the block of a `retry_on` that matches `error`; false when none has a block.
    # `arguments` is the job's stored JSON.
    def __retries_exhausted(error : Exception, arguments : String) : Bool
      false
    end

    # Called at shutdown for each run of this job still going when `shutdown_timeout`
    # ends, before the job is put back for another process. The run's fiber may still be
    # going. Release here what the run holds, for example a row it marked as taken, so
    # the next run can take it again. Errors raised here are logged and ignored.
    def on_interrupted : Nil
    end

    macro job_name(value)
      def self.job_name : String
        {{value}}
      end
    end

    macro queue(name)
      def self.queue_name : String
        {{name.id.stringify}}
      end
    end

    macro priority(value)
      def self.priority : Int32
        {{value}}
      end
    end

    # `retry 5` runs a job up to six times. `backoff` takes the retry number (1 for the
    # first retry) and returns the wait before it.
    macro retry(count, backoff = nil)
      def self.retries : Int32
        {{count}}
      end
      {% if backoff %}
        def self.backoff(attempt : Int32) : Time::Span
          ({{backoff}}).call(attempt)
        end
      {% end %}
    end

    # Keeps at most one job per key waiting or running: enqueueing again while one is
    # scheduled, ready or running stores nothing and returns that job with `duplicate?`.
    # The key is all arguments, or what `key` returns for some of them, named and typed
    # as in `perform`: `unique key: ->(user_id : Int64) { "user:#{user_id}" }`.
    # `set(unique: false)` skips the check for one enqueue.
    macro unique(key = nil)
      def self.__unique_key(arguments : String) : String?
        {% if key %}
          {% raise "unique key must be a proc literal: ->(user_id : Int64) { ... }" unless key.is_a?(ProcLiteral) %}
          values = Arguments.from_json(arguments)
          ({{key}}).call({{key.args.map { |arg| "values.#{arg.name}".id }.splat}}).to_s
        {% else %}
          Digest::SHA256.hexdigest(arguments)
        {% end %}
      end
    end

    # Drops the job without retrying when `perform` raises one of these errors.
    macro discard_on(*classes)
      def self.__discard?(error : Exception) : Bool
        {% for klass in classes %}
          return true if error.is_a?({{klass}})
        {% end %}
        {% if @type.class.methods.any? { |method| method.name == "__discard?" } %}
          previous_def
        {% else %}
          super
        {% end %}
      end
    end

    # Retries these errors up to `attempts` runs in total, waiting `wait` between runs
    # (or the job's backoff when nil), instead of using `retry`. `wait` is a span, or a
    # proc that takes the run that raised (1 for the first) and returns the span:
    # `wait: ->(attempt : Int32) { (attempt ** 2).seconds }`.
    #
    # With a block, the block runs on the job when the last run raises, with the error
    # and the job's arguments (the `Arguments` of `perform`), and the job ends as
    # `finished` instead of `failed`, as `retry_on` with a block does in Active Job. If
    # the block raises, the job fails with the original error.
    #
    # ```
    # retry_on Upstream::Error, attempts: 3 do |error, arguments|
    #   mark_task_failed(arguments.task_id, error.message)
    # end
    # ```
    macro retry_on(*classes, attempts, wait = nil, &block)
      def self.__retry_rule(error : Exception, attempt : Int32) : {Int32, Time::Span?}?
        {% for klass in classes %}
          if error.is_a?({{klass}})
            {% if wait.is_a?(ProcLiteral) %}
              return { {{attempts}}.to_i32, ({{wait}}).call(attempt).as(Time::Span?) }
            {% else %}
              return { {{attempts}}.to_i32, {{wait}}.as(Time::Span?) }
            {% end %}
          end
        {% end %}
        {% if @type.class.methods.any? { |method| method.name == "__retry_rule" } %}
          previous_def
        {% else %}
          super
        {% end %}
      end

      {% if block %}
        {% if block.args.size > 2 %}
          {% raise "retry_on block takes at most two parameters: the error and the job's arguments" %}
        {% end %}
        def __retries_exhausted(error : Exception, arguments : String) : Bool
          {% for klass in classes %}
            if error.is_a?({{klass}})
              {% if block.args.size >= 1 %}
                {{block.args[0].id}} = error.as({{klass}})
              {% end %}
              {% if block.args.size == 2 %}
                {{block.args[1].id}} = Arguments.from_json(arguments)
              {% end %}
              {{block.body}}
              return true
            end
          {% end %}
          {% if @type.methods.any? { |method| method.name == "__retries_exhausted" } %}
            previous_def
          {% else %}
            super
          {% end %}
        end
      {% end %}
    end

    macro inherited
      macro finished
        \{% perform = @type.methods.find { |method| method.name == "perform" } %}
        \{% for ancestor in @type.ancestors %}
          \{% perform = perform || ancestor.methods.find { |method| method.name == "perform" } %}
        \{% end %}
        \{% raise "#{@type} must not be private: the queue finds job classes by name" if @type.private? %}
        \{% if perform %}
          \{% raise "#{@type}#perform must not take a block" if perform.block_arg || perform.accepts_block? %}
          \{% raise "#{@type}#perform must not use splat parameters" if perform.splat_index || perform.double_splat %}
          \{% for arg in perform.args %}
            \{% raise "#{@type}#perform: parameter #{arg.name} needs a type" if arg.restriction.is_a?(Nop) %}
          \{% end %}
          \{% if @type.methods.select { |method| method.name == "perform" }.size > 1 %}
            \{% raise "#{@type} must define perform only once" %}
          \{% end %}

          # The arguments stored with each job of this class.
          struct Arguments
            include JSON::Serializable

            \{% for arg in perform.args %}
              getter \{{arg.name}} : \{{arg.restriction}}\{% unless arg.default_value.is_a?(Nop) %} = \{{arg.default_value}}\{% end %}
            \{% end %}

            def initialize(\{{perform.args.map { |arg| "@#{arg.name} : #{arg.restriction}".id }.splat}})
            end

            def_equals \{{perform.args.map(&.name).splat}}

            # :nodoc:
            def self.job_name : String
              \{{@type}}.job_name
            end
          end

          # Arguments with the same parameters as `perform`, for example to compare in specs.
          def self.arguments(\{% unless perform.args.empty? %}*, \{{perform.args.splat}}\{% end %}) : Arguments
            Arguments.new(\{{perform.args.map(&.name).splat}})
          end

          # Enqueue options set with `set`; its `enqueue` takes the same parameters as `perform`.
          struct Configured
            getter options : Slate::Options

            def initialize(@options : Slate::Options)
            end

            def set(*, wait : Time::Span? = nil, at : Time? = nil, queue : String | Symbol | Nil = nil,
                    priority : Int32? = nil, unique : Bool? = nil, batch : Slate::Batch? = nil) : Configured
              Configured.new(options.merge(wait: wait, at: at, queue: queue, priority: priority, unique: unique,
                batch_id: batch.try(&.id)))
            end

            # A job to enqueue later, such as a batch callback; keeps `queue` and `priority`.
            def prepare(\{% unless perform.args.empty? %}*, \{{perform.args.splat}}\{% end %}) : Slate::Prepared
              arguments = Arguments.new(\{{perform.args.map(&.name).splat}})
              Slate::Prepared.new(\{{@type}}.job_name, arguments.to_json, options.queue, options.priority)
            end

            def enqueue(__db\{% unless perform.args.empty? %}, *, \{{perform.args.splat}}\{% end %}) : Slate::Enqueued
              arguments = Arguments.new(\{{perform.args.map(&.name).splat}})
              Slate.enqueue(__db, \{{@type}}, arguments.to_json, options)
            end

            # Adds jobs with `bulk.add(...)` in the block, then inserts them.
            def enqueue_all(__db, & : Bulk ->) : Array(Slate::Enqueued)
              bulk = Bulk.new
              yield bulk
              bulk.arguments.map do |arguments|
                Slate.enqueue(__db, \{{@type}}, arguments.to_json, options)
              end
            end
          end

          # Collects jobs for `enqueue_all`; `add` takes the same parameters as `perform`.
          struct Bulk
            getter arguments = [] of Arguments

            def add(\{% unless perform.args.empty? %}*, \{{perform.args.splat}}\{% end %}) : Nil
              @arguments << Arguments.new(\{{perform.args.map(&.name).splat}})
            end
          end

          def self.set(*, wait : Time::Span? = nil, at : Time? = nil, queue : String | Symbol | Nil = nil,
                       priority : Int32? = nil, unique : Bool? = nil, batch : Slate::Batch? = nil) : Configured
            Configured.new(Slate::Options.new).set(wait: wait, at: at, queue: queue, priority: priority,
              unique: unique, batch: batch)
          end

          # A job to enqueue later, such as a batch callback, with the same parameters as `perform`.
          def self.prepare(\{% unless perform.args.empty? %}*, \{{perform.args.splat}}\{% end %}) : Slate::Prepared
            set.prepare(\{% unless perform.args.empty? %}\{{perform.args.map { |arg| "#{arg.name}: #{arg.name}".id }.splat}}\{% end %})
          end

          def self.enqueue(__db\{% unless perform.args.empty? %}, *, \{{perform.args.splat}}\{% end %}) : Slate::Enqueued
            set.enqueue(__db\{% unless perform.args.empty? %}, \{{perform.args.map { |arg| "#{arg.name}: #{arg.name}".id }.splat}}\{% end %})
          end

          def self.enqueue_all(__db, & : Bulk ->) : Array(Slate::Enqueued)
            set.enqueue_all(__db) { |bulk| yield bulk }
          end

          # Runs the job now in this fiber, through the worker's `build_job` and
          # `around_perform`, without storing it. For tests and scripts.
          def self.perform_now(__worker : Slate::Worker\{% unless perform.args.empty? %}, *, \{{perform.args.splat}}\{% end %})
            job = __worker.build_job(new).as(\{{@type}})
            job.__context(0_i64, 1, queue_name, Time.utc)
            __worker.around_perform(job) do
              job.perform(\{{perform.args.map { |arg| "#{arg.name}: #{arg.name}".id }.splat}})
              nil
            end
          end

          # :nodoc:
          def __perform(json : String)
            arguments = Arguments.from_json(json)
            perform(\{{perform.args.map { |arg| "#{arg.name}: arguments.#{arg.name}".id }.splat}})
          end
        \{% elsif !@type.abstract? %}
          \{% raise "#{@type} must define perform" %}
        \{% end %}
      end
    end
  end
end
