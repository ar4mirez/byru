# Each forked process draws default random numbers of its own, by every way to
# fork, before and after `srand`. Only whether values are the same is printed.

LONG = (0..10**5).to_a

DRAWS = {
  "rand" => -> { rand(2**64) },
  "rand Float" => -> { [rand, rand] },
  "rand Range" => -> { rand(0..2**64) },
  "Random.rand" => -> { Random.rand(2**64) },
  "Random.random_number" => -> { Random.random_number(2**64) },
  "Random.bytes" => -> { Random.bytes(16).unpack1("H*") },
  "Random.seed" => -> { Random.seed },
  "shuffle" => -> { (0..40).to_a.shuffle },
  "shuffle!" => -> { (0..40).to_a.shuffle! },
  "sample" => -> { Array.new(4) { LONG.sample } },
  "sample(n)" => -> { LONG.sample(4) },
}

# What `draw` gives in a child made by each way, as text.
def piped
  reader, writer = IO.pipe
  yield reader, writer
  writer.close
  text = reader.read
  reader.close
  text
end

def report(writer, text)
  writer.write(text)
  writer.close
  exit!(0)
end

WAYS = {
  "fork with a block" => lambda do |draw|
    piped { |_, w| Process.wait(fork { report(w, draw.call.inspect) }) }
  end,
  "fork without one" => lambda do |draw|
    piped do |_, w|
      pid = fork
      report(w, draw.call.inspect) if pid.nil?
      Process.wait(pid)
    end
  end,
  "Process.fork" => lambda do |draw|
    piped { |_, w| Process.wait(Process.fork { report(w, draw.call.inspect) }) }
  end,
  "Process._fork" => lambda do |draw|
    piped do |_, w|
      pid = Process._fork
      report(w, draw.call.inspect) if pid == 0
      Process.wait(pid)
    end
  end,
  "IO.popen with a block" => lambda do |draw|
    IO.popen("-") { |io| io ? io.read : print(draw.call.inspect) }
  end,
  "IO.popen without one" => lambda do |draw|
    io = IO.popen("-")
    if io.nil?
      print draw.call.inspect
      $stdout.flush
      exit!(0)
    end
    text = io.read
    io.close
    text
  end,
  "fork in a thread" => lambda do |draw|
    Thread.new { piped { |_, w| Process.wait(fork { report(w, draw.call.inspect) }) } }.value
  end,
  # The child draws nothing itself, so the grandchild is the first to.
  "fork in a fork" => lambda do |draw|
    piped do |_, w|
      Process.wait(fork do
        Process.wait(fork { report(w, draw.call.inspect) })
        exit!(0)
      end)
    end
  end,
  "Process.daemon" => lambda do |draw|
    piped do |_, w|
      Process.wait(fork do
        # Drawn from first, so what the daemon has is what it is given.
        srand(42)
        Process.daemon(true, true)
        report(w, draw.call.inspect)
      end)
    end
  end,
}

def verdict(values)
  return "NOTHING" if values.any? { |value| value.nil? || value.empty? }
  values.uniq.size == values.size ? "different" : "SAME"
end

def compare(title)
  puts "-- #{title}"
  WAYS.each do |way, run|
    verdicts = DRAWS.map do |name, draw|
      yield
      values = Array.new(2) { run.call(draw) }
      # And none of them is what the parent draws next.
      values << draw.call.inspect
      [name, verdict(values)]
    end
    puts "#{way}:"
    verdicts.each { |name, answer| puts "  #{name}: #{answer}" }
  end
end

compare("after rand") { rand }
compare("after srand(42)") { srand(42) }

puts "-- a child and its own child"
srand(42)
both = piped do |_, w|
  Process.wait(fork do
    mine = rand(2**64)
    inner = piped { |_, iw| Process.wait(fork { report(iw, rand(2**64).to_s) }) }
    report(w, "#{mine} #{inner} #{rand(2**64)}")
  end)
end
puts verdict(both.split + [rand(2**64).to_s])

puts "-- the seed in a child"
srand(42)
child = lambda { |&body| piped { |_, w| Process.wait(fork { report(w, body.call.inspect) }) } }
puts "Random.seed is 42: #{child.call { Random.seed == 42 }}"
puts "Random.seed stays: #{child.call { Random.seed == Random.seed }}"
puts "srand answers 42: #{child.call { srand(7) == 42 }}"
puts "srand answers Random.seed: #{child.call { seed = Random.seed; srand(7) == seed }}"
puts "srand, then rand: #{child.call { srand(7); [Random.seed, rand(1000), rand(1000)] }}"
seeds = Array.new(3) { child.call { srand(7) } }
puts "what srand answers: #{verdict(seeds)}"

puts "-- an overridden _fork"
module Hook
  def _fork
    pid = super
    $in_hook = rand(2**64) if pid == 0
    pid
  end
end
Process.singleton_class.prepend(Hook)
srand(42)
parent = Random.new(42).rand(2**64)
hooked = Array.new(3) { child.call { $in_hook } }
puts "drawn in it: #{verdict(hooked + [parent.to_s])}"
puts "drawn after it: #{verdict(Array.new(3) { child.call { rand(2**64) } })}"

puts "-- a generator of the program's own"
OWN = Random.new(5)
puts "rand: #{verdict(Array.new(3) { child.call { OWN.rand(2**64) } })}"
puts "shuffle: #{verdict(Array.new(3) { child.call { (0..40).to_a.shuffle(random: OWN) } })}"
puts "seed: #{child.call { OWN.seed }}"

puts "-- the parent's sequence"
srand(42)
p rand(1000), rand
child.call { rand }
p rand(1000), rand
Process.wait(fork { srand(1); rand; exit!(0) })
p [1, 2, 3, 4, 5, 6].shuffle, Random.bytes(4).unpack1("H*")
IO.popen("-") { |io| io ? io.read : rand }
p (0..99).to_a.sample(3), Random.seed, rand(1000)
p srand(1)

puts "-- a subclass's class methods"
class Sub < Random
  def self.new_seed = 5
  def initialize(*) = raise("the default generator is not a Sub")
end
SUB_DRAWS = {
  "Sub.rand" => -> { Sub.rand(2**64) },
  "Sub.random_number" => -> { Sub.random_number(2**64) },
  "Sub.bytes" => -> { Sub.bytes(16).unpack1("H*") },
  "Sub.seed" => -> { Sub.seed },
  "Sub.srand" => -> { Sub.srand(7) },
}
{
  "after Sub.rand" => -> { Sub.rand },
  "after Sub.srand" => -> { Sub.srand },
  "after Sub.srand(42)" => -> { Sub.srand(42) },
}.each do |title, before|
  puts "#{title}:"
  SUB_DRAWS.each do |name, draw|
    before.call
    puts "  #{name}: #{verdict(Array.new(3) { child.call(&draw) } << draw.call.inspect)}"
  end
end
Sub.srand
puts "seeded by new_seed: #{Random.seed == 5}"
Sub.srand(42)
p Sub.seed, Random.seed
p Sub.rand(1000), rand(1000), Random.rand(1000), Sub.random_number(1000), Sub.bytes(4).unpack1("H*")
puts "in a child: #{child.call { Sub.srand(7); [Random.seed, Sub.seed, rand(1000), Sub.rand(1000)] }}"
p Sub.rand(1000), srand(3), Sub.seed, Sub.srand(4), Random.seed

puts "-- a Ractor made in a child"
srand(42)
puts "rand: #{verdict(Array.new(3) { child.call { Ractor.new { rand(2**64) }.value } })}"
puts "after srand(42): #{child.call { Ractor.new { srand(42); [rand(1000), rand(1000)] }.value }}"
