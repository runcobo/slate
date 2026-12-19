module Slate
  # Queues one group of fibers takes jobs from. A list is strict order: a later queue
  # is read only when the earlier ones have no ready job. Weights pick the first queue
  # to read at random in proportion, then the others. `*` at the end of a list stands
  # for every queue not named in the process.
  class Group
    ALL = "*"

    getter name : String
    getter concurrency : Int32
    getter strict : Array(String)?
    getter weights : Hash(String, Int32)?

    def initialize(@name : String, @concurrency : Int32, queues)
      raise ArgumentError.new("Queue group #{@name}: concurrency must be positive") unless @concurrency > 0
      @strict, @weights = Group.parse(queues)
      validate
    end

    # The queues this group names, without `*`.
    def named : Array(String)
      (strict || weights.not_nil!.keys).reject(ALL)
    end

    def all? : Bool
      strict.try(&.includes?(ALL)) || false
    end

    # The order to read queues in for one claim, before `*` is expanded.
    def order(random : Random? = nil) : Array(String)
      if list = strict
        return list.dup
      end
      remaining = weights.not_nil!.dup
      order = [] of String
      until remaining.empty?
        total = remaining.values.sum
        pick = random ? random.rand(total) : rand(total)
        name = remaining.find! do |_, weight|
          pick -= weight
          pick < 0
        end[0]
        order << name
        remaining.delete(name)
      end
      order
    end

    def to_json(json : JSON::Builder)
      json.object do
        json.field "name", name
        json.field "concurrency", concurrency
        if list = strict
          json.field "queues", list
        else
          json.field "weights", weights
        end
      end
    end

    # A list (`[:urgent, :default, :*]`) or weights (`{urgent: 3, default: 1}`).
    def self.parse(queues : Nil) : {Array(String)?, Hash(String, Int32)?}
      {[ALL], nil}
    end

    def self.parse(queues : Enumerable(Symbol | String)) : {Array(String)?, Hash(String, Int32)?}
      {queues.map(&.to_s).to_a, nil}
    end

    def self.parse(queues : NamedTuple) : {Array(String)?, Hash(String, Int32)?}
      weights = {} of String => Int32
      queues.each { |name, weight| weights[name.to_s] = weight.to_i32 }
      {nil, weights}
    end

    def self.parse(queues : Hash(String, Int32) | Hash(Symbol, Int32)) : {Array(String)?, Hash(String, Int32)?}
      {nil, queues.to_h { |name, weight| {name.to_s, weight} }}
    end

    # `urgent,default,*` (strict) or `urgent:3,default:1` (weights), as in SLATE_QUEUES.
    def self.parse_text(text : String) : Array(String) | Hash(String, Int32)
      items = text.split(',').map(&.strip).reject(&.empty?)
      raise ArgumentError.new("SLATE_QUEUES is empty") if items.empty?
      weighted = items.count(&.includes?(':'))
      return items if weighted == 0
      raise ArgumentError.new("SLATE_QUEUES mixes weights with a plain list: #{text}") unless weighted == items.size
      items.to_h do |item|
        name, weight = item.split(':', 2)
        value = weight.to_i32? || raise ArgumentError.new("SLATE_QUEUES has an invalid weight: #{item}")
        {name.strip, value}
      end
    end

    private def validate
      if list = strict
        raise ArgumentError.new("Queue group #{name} has no queues") if list.empty?
        raise ArgumentError.new("Queue group #{name} names a queue twice") if list.uniq.size != list.size
        if index = list.index(ALL)
          raise ArgumentError.new("Queue group #{name}: * must come last") unless index == list.size - 1
        end
      else
        weights = self.weights.not_nil!
        raise ArgumentError.new("Queue group #{name} has no queues") if weights.empty?
        raise ArgumentError.new("Queue group #{name}: * is only allowed at the end of a list") if weights.has_key?(ALL)
        raise ArgumentError.new("Queue group #{name}: weights must be positive") unless weights.values.all?(&.> 0)
      end
      raise ArgumentError.new("Queue group #{name} has an empty queue name") if named.any?(&.empty?)
    end
  end

  # Adds groups and recurring jobs in the block of `Slate.run`.
  class Setup
    getter groups = [] of Group
    getter recurring = [] of Recurring

    # A group of queues with its own concurrency, for example to run a queue one job at a time.
    def group(name : String | Symbol, *, concurrency : Int32, queues) : Nil
      @groups << Group.new(name.to_s, concurrency, queues)
    end

    # Enqueues `job` on a schedule: `every: 10.minutes` (at multiples of the interval)
    # or `cron: "0 3 * * *"`, read in `timezone` (UTC by default). `args` are the job's
    # arguments, checked against `perform` at compile time. Each run is enqueued once
    # however many workers run; runs missed while no worker ran are skipped.
    def recurring(name : String | Symbol, job : J.class, *, every : Time::Span? = nil, cron : String? = nil,
                  timezone : String? = nil, args = NamedTuple.new, queue : String | Symbol | Nil = nil,
                  priority : Int32? = nil) : Nil forall J
      name = name.to_s
      raise ArgumentError.new("Recurring #{name}: give every or cron, not both") if every && cron
      schedule = if span = every
                   raise ArgumentError.new("Recurring #{name}: timezone needs cron") if timezone
                   Schedule::Every.new(span)
                 elsif expression = cron
                   Schedule::Cron.new(expression, timezone ? Time::Location.load(timezone) : Time::Location::UTC)
                 else
                   raise ArgumentError.new("Recurring #{name}: give every or cron")
                 end
      raise ArgumentError.new("Recurring #{name} is defined twice") if @recurring.any? { |task| task.name == name }
      options = Options.new(queue: queue.try(&.to_s), priority: priority)
      @recurring << Recurring.new(name, schedule, job, job.arguments(**args).to_json, options)
    end
  end

  # :nodoc:
  def self.check_groups(groups : Array(Group)) : Nil
    names = groups.flat_map(&.named)
    duplicate = names.find { |name| names.count(name) > 1 }
    raise ArgumentError.new("Queue #{duplicate} appears in more than one place") if duplicate
    groups.skip(1).each do |group|
      raise ArgumentError.new("Queue group #{group.name}: * is only allowed in the main queues") if group.all?
    end
    group_names = groups.map(&.name)
    raise ArgumentError.new("Queue group names must be unique") unless group_names.uniq.size == group_names.size
  end
end
