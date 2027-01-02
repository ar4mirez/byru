# A raise, a signal and a Timeout reach a long sort while it runs, where CRuby
# asks each element's `<=>`, and leave a program what CRuby does. Nothing here
# depends on how fast the machine is: a sort that was over too soon is made
# again of twice as many.
require "tempfile"
require "timeout"

class Stop < StandardError; end

def numbers(count, most)
  state = 99
  Array.new(count) { state = (state * 1_103_515_245 + 12_345) % 2_147_483_648; state / 7 % most }
end

# Arrays that are long in comparing, so that not many take a while to sort.
SAME = [1] * 60
KINDS = {
  arrays: ->(n, _) { [*SAME, n] },
  symbols: ->(n, _) { :"name#{n}" }
}
SORTS = {
  sort: ->(list) { list.sort },
  sort!: ->(list) { list.sort! },
  sort_by: ->(list) { list.sort_by!(&:itself).sort_by(&:itself) },
  min: ->(list) { list.min(list.size / 20) },
  minmax: ->(list) { Array.new(40) { list.minmax } }
}

def in_order?(list)
  at = 1
  at += 1 while at < list.size && (list[at - 1] <=> list[at]) <= 0
  at == list.size
end

# Lists of twice as many each time, until the block answers that it was met.
def until_met(make, count = 10_000)
  loop do
    list = numbers(count, 1_000_000).each_with_index.map(&make)
    answer = yield list
    # Not kept by a thread that was given it.
    list.clear unless list.frozen?
    return answer if answer
    raise "never met" if count > 8_000_000
    count *= 2
  end
end

# Whether the innermost of CRuby's own methods running is one of these.
def sorting?(lines) = lines.any? { |line| line.match?(/in '(Array|Enumerable)#(sort|sort!|sort_by|sort_by!|min|minmax)'/) }

KINDS.each do |kind, make|
  SORTS.each do |name, sort|
    next if kind == :symbols && name != :sort
    print kind, " ", name, ": "
    puts until_met(make, kind == :symbols ? 100_000 : 10_000) { |list|
      before = list.dup
      started = false
      thread = Thread.new do
        Thread.current.report_on_exception = false
        started = true
        sort.(list)
        nil
      rescue Stop => error
        error
      end
      Thread.pass until started
      thread.raise(Stop, "now")
      error = begin
        thread.value
      rescue Stop
        nil
      end
      next unless error && sorting?(error.backtrace)
      again = list.sort
      kept = again == before.sort && !list.frozen?
      "raised #{error.message}, elements kept #{kept}, sorts again #{in_order?(again)}"
    }
  end
end

# A handler that returns: the sort goes on, and what the handler did to the
# Array is not in what was being sorted.
# Another process sends them, since a thread of this one would wait for a turn.
trap(:USR1, "IGNORE")
sender = spawn("/bin/sh", "-c", "while kill -USR1 #{Process.pid}; do sleep 0.01; done", err: File::NULL)

CHANGES = {
  nothing: ->(_) {},
  push: ->(list) { list << list[0] },
  clear: ->(list) { list.clear },
  freeze: ->(list) { list.freeze }
}
CHANGES.each do |change, apply|
  %i[sort sort! min].each do |name|
    next if name == :min && change != :clear
    print "signal, ", change, ", ", name, ": "
    puts until_met(KINDS[:arrays], 3_000) { |list|
      before = list.dup
      met = 0
      sorting = false
      trap(:USR1) do
        if sorting && sorting?(caller)
          apply.(list) if met == 0
          met += 1
        end
      end
      sorting = true
      answer = begin
        name == :min ? list.min(list.size / 20) : list.__send__(name)
      rescue FrozenError => error
        error.class
      end
      sorting = false
      next if met == 0
      # `min` looks at the Array itself, and so at no more of one that is cleared.
      right = if answer == FrozenError then answer
              elsif name == :min then in_order?(answer)
              else answer == before.sort
              end
      "right #{right}, size kept #{list.size == before.size}, frozen #{list.frozen?}"
    }
  end
end
trap(:USR1, "IGNORE")

# A `<=>` replaced in the middle is asked from then on.
print "replaced: "
puts until_met(KINDS[:arrays], 3_000) { |list|
  $asked = 0
  sorting = false
  trap(:USR1) do
    if sorting && !Array.method_defined?(:was)
      Array.class_eval do
        alias_method :was, :<=>
        define_method(:<=>) { |other| $asked += 1; was(other) }
      end
    end
  end
  sorting = true
  answer = list.sort
  sorting = false
  next unless Array.method_defined?(:was)
  asked = $asked
  Array.class_eval do
    alias_method :<=>, :was
    remove_method :was
  end
  "asked #{asked > 0}, in order #{in_order?(answer)}" if asked > 0
}
trap(:USR1, "IGNORE")
Process.kill(:KILL, sender)
Process.wait(sender)

# The handler of a main thread that waits for a lock on a file, which a signal
# does not end by itself, runs while another thread sorts.
print "signal, main in flock: "
Tempfile.create("sorts") do |holder|
  waiter = File.open(holder.path)
  puts until_met(KINDS[:arrays]) { |list|
    holder.flock(File::LOCK_EX)
    main = Thread.current
    met = false
    thread = nil
    trap(:USR1) { met ||= sorting?(thread.backtrace || []) if thread }
    thread = Thread.new do
      Thread.pass until main.stop?
      once = spawn("/bin/sh", "-c", "sleep 0.05; kill -USR1 #{Process.pid}")
      sorted = list.sort
      holder.flock(File::LOCK_UN)
      Process.wait(once)
      in_order?(sorted)
    end
    locked = waiter.flock(File::LOCK_EX)
    waiter.flock(File::LOCK_UN)
    right = thread.value
    "before the end, in order #{right}, locked #{locked}" if met
  }
  waiter.close
end
trap(:USR1, "IGNORE")

print "timeout: "
puts until_met(KINDS[:arrays], 3_000) { |list|
  begin
    Timeout.timeout(0.001) { list.sort }
    nil
  rescue Timeout::Error => error
    "#{error.class}: #{error.message}"
  end
}

# One that the thread holds back waits for the end of the block.
print "held back: "
puts until_met(KINDS[:arrays]) { |list|
  started = sorted = false
  thread = Thread.new do
    Thread.handle_interrupt(Stop => :never) do
      started = true
      sorted = in_order?(list.sort)
    end
    nil
  rescue Stop
    "raised after the sort, in order #{sorted}"
  end
  Thread.pass until started
  thread.raise(Stop)
  thread.value
}

print "killed: "
puts until_met(KINDS[:arrays]) { |list|
  started = ended = false
  thread = Thread.new { started = true; list.sort; ended = true }
  Thread.pass until started
  thread.kill.join
  "before the end, #{thread.status.inspect}" unless ended
}
