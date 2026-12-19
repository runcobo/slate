module Slate
  # When a recurring task runs: `next_after(time)` is the first run strictly after `time`.
  abstract class Schedule
    abstract def next_after(time : Time) : Time

    # Runs at multiples of `span` counted from the Unix epoch, so every process agrees on
    # the run times: `every: 30.minutes` runs at :00 and :30.
    class Every < Schedule
      getter span : Time::Span

      def initialize(@span : Time::Span)
        raise ArgumentError.new("A recurring interval must be at least a second") if @span < 1.second
      end

      def next_after(time : Time) : Time
        step = @span.total_nanoseconds.to_i128
        elapsed = (time - Time::UNIX_EPOCH).total_nanoseconds.to_i128
        Time::UNIX_EPOCH + ((elapsed // step + 1) * step).to_i64.nanoseconds
      end

      def to_s(io : IO) : Nil
        io << "every " << @span
      end
    end

    # A five-field cron expression: minute, hour, day of month, month, day of week.
    # Fields take `*`, numbers, ranges (`1-5`), steps (`*/15`, `0-30/10`) and lists
    # (`1,15`); months and days of the week also take names (`jan`, `mon`), and 7 is
    # Sunday. When both day fields are restricted a day matching either one runs, as in
    # cron. Times are read in `location`.
    class Cron < Schedule
      MONTHS = %w[jan feb mar apr may jun jul aug sep oct nov dec]
      DAYS   = %w[sun mon tue wed thu fri sat]
      # Looking further ahead than this means the expression never matches (Feb 30).
      HORIZON = 5 * 366

      getter expression : String
      getter location : Time::Location

      @minutes : Array(Int32)
      @hours : Array(Int32)
      @days : Set(Int32)
      @months : Set(Int32)
      @weekdays : Set(Int32)
      @any_day : Bool
      @any_weekday : Bool

      def initialize(@expression : String, @location : Time::Location = Time::Location::UTC)
        fields = @expression.split
        raise ArgumentError.new("A cron expression needs five fields: #{@expression}") unless fields.size == 5
        @minutes = field(fields[0], 0, 59).to_a.sort!
        @hours = field(fields[1], 0, 23).to_a.sort!
        @days = field(fields[2], 1, 31)
        @months = field(fields[3], 1, 12, MONTHS, 1)
        @weekdays = field(fields[4], 0, 7, DAYS, 0).map { |day| day % 7 }.to_set
        @any_day = fields[2] == "*"
        @any_weekday = fields[4] == "*"
      end

      def next_after(time : Time) : Time
        local = time.in(@location)
        day = Time.local(local.year, local.month, local.day, location: @location)
        HORIZON.times do |offset|
          date = day.shift(days: offset)
          next unless @months.includes?(date.month) && day?(date)
          @hours.each do |hour|
            @minutes.each do |minute|
              candidate = Time.local(date.year, date.month, date.day, hour, minute, location: @location)
              return candidate.to_utc if candidate > time
            end
          end
        end
        raise ArgumentError.new("The cron expression never matches: #{@expression}")
      end

      def to_s(io : IO) : Nil
        io << "cron " << @expression
        io << " " << @location.name unless @location.utc?
      end

      private def day?(date : Time) : Bool
        in_month = @days.includes?(date.day)
        in_week = @weekdays.includes?(date.day_of_week.value % 7)
        return in_month && in_week if @any_day || @any_weekday
        in_month || in_week
      end

      private def field(text : String, min : Int32, max : Int32, names : Array(String)? = nil, first = 0) : Set(Int32)
        values = Set(Int32).new
        text.split(',').each do |part|
          range, _, step_text = part.partition('/')
          step = step_text.empty? ? 1 : (step_text.to_i32? || invalid(text))
          invalid(text) unless step > 0
          low, high = if range == "*"
                        {min, max}
                      elsif range.includes?('-')
                        from, to = range.split('-', 2)
                        {value(from, names, first, text), value(to, names, first, text)}
                      else
                        start = value(range, names, first, text)
                        {start, step_text.empty? ? start : max}
                      end
          invalid(text) unless min <= low <= high <= max
          (low..high).step(step) { |item| values << item }
        end
        values
      end

      private def value(text : String, names : Array(String)?, first : Int32, field : String) : Int32
        if names && (index = names.index(text.downcase))
          return index + first
        end
        text.to_i32? || invalid(field)
      end

      private def invalid(text : String) : NoReturn
        raise ArgumentError.new("Invalid cron field #{text.inspect} in #{@expression.inspect}")
      end
    end
  end

  # A job enqueued on a schedule by `Setup#recurring`.
  class Recurring
    getter name : String
    getter schedule : Schedule
    getter job_class : Job.class
    getter arguments : String
    getter options : Options

    def initialize(@name : String, @schedule : Schedule, @job_class : Job.class, @arguments : String, @options : Options)
    end

    def to_json(json : JSON::Builder)
      json.object do
        json.field "name", name
        json.field "schedule", schedule.to_s
        json.field "job", job_class.job_name
      end
    end
  end
end
