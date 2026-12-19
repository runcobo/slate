module Slate
  # A job to enqueue later, built by `Job.prepare` with the same parameters as
  # `perform`: a batch stores it and enqueues it when the batch ends.
  struct Prepared
    include JSON::Serializable

    getter job_name : String
    getter arguments : String
    getter queue : String?
    getter priority : Int32?

    def initialize(@job_name : String, @arguments : String, @queue : String? = nil, @priority : Int32? = nil)
    end
  end

  # A group of jobs tracked as a whole. Once the batch is sealed and none of its jobs
  # is scheduled, ready or running, a worker enqueues `on_complete`, and `on_success`
  # when every job finished. `on_death` is enqueued once, when the first job fails or
  # is discarded. Callbacks run at most once and up to one poll interval late.
  #
  # ```
  # batch = Slate::Batch.create(db, description: "Import #{import.id}",
  #   on_success: Imports::FinishedJob.prepare(import_id: import.id)) do |batch|
  #   rows.each { |row| Imports::RowJob.set(batch: batch).enqueue(db, row_id: row.id) }
  # end
  # ```
  struct Batch
    # The callbacks stored with a batch.
    struct Callbacks
      include JSON::Serializable

      getter on_success : Prepared?
      getter on_complete : Prepared?
      getter on_death : Prepared?

      def initialize(@on_success : Prepared? = nil, @on_complete : Prepared? = nil, @on_death : Prepared? = nil)
      end
    end

    # Counts of a batch's jobs by state, read when asked.
    record Progress, pending : Int64, finished : Int64, failed : Int64, discarded : Int64 do
      def total : Int64
        pending + finished + failed + discarded
      end

      # Whether no job is scheduled, ready or running.
      def done? : Bool
        pending == 0
      end
    end

    getter id : Int64

    def initialize(@id : Int64)
    end

    # Stores a batch, yields it to add jobs with `set(batch: batch)`, then seals it:
    # callbacks never run before the block returns, even if every job already finished.
    # Inside a transaction the batch, its jobs and the seal commit together; if the block
    # raises outside one, the batch stays unsealed and its callbacks never run.
    def self.create(source, *, description : String? = nil, on_success : Prepared? = nil,
                    on_complete : Prepared? = nil, on_death : Prepared? = nil, & : Batch ->) : Batch
      e = Slate.executor(source)
      store = Store.for(e)
      callbacks = Callbacks.new(on_success, on_complete, on_death)
      batch = new(store.create_batch(e, description, callbacks.to_json, Time.utc))
      yield batch
      store.seal_batch(e, batch.id, Time.utc)
      batch
    end

    # How many of the batch's jobs are pending, finished, failed and discarded.
    def self.progress(source, id : Int64) : Progress
      e = Slate.executor(source)
      counts = Hash(String, Int64).new(0_i64)
      Store.for(e).batch_progress(e, id).each { |status, jobs| counts[status] += jobs }
      Progress.new(counts["scheduled"] + counts["ready"] + counts["running"], counts["finished"],
        counts["failed"], counts["discarded"])
    end

    # :ditto:
    def progress(source) : Progress
      Batch.progress(source, id)
    end
  end

  # The class of the job stored under `job_name`, or nil for an unknown name.
  def self.job_class(job_name : String) : Job.class | Nil
    {% begin %}
      case job_name
      {% for job in Job.all_subclasses.reject(&.abstract?) %}
      when {{job}}.job_name then {{job}}
      {% end %}
      else
        nil
      end
    {% end %}
  end

  # :nodoc:
  # Enqueues a stored callback on `source`; logs and skips one whose class is gone.
  def self.enqueue_prepared(source, prepared : Prepared) : Enqueued?
    job_class = job_class(prepared.job_name)
    unless job_class
      Log.error &.emit("queue_batch_callback_unknown", job_name: prepared.job_name)
      return nil
    end
    enqueue(source, job_class, prepared.arguments, Options.new(queue: prepared.queue, priority: prepared.priority))
  end
end
