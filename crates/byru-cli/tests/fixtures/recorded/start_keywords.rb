# The keywords a Fiber or a Thread is started with reach its block as
# keywords, and an explicit Hash stays an argument.
Thread.report_on_exception = false

def show(name)
  result = begin
    yield.inspect
  rescue Exception => e
    "#{e.class}: #{e.message}"
  end
  puts "#{name}: #{result}"
end

def takes(*args, **keywords) = [args, keywords]
def flagged = Hash.ruby2_keywords_hash({ k: 2 })

class Target
  def self.optional(a = :none, k: 1) = [a, k]
  def self.rest(*a) = a
  def self.both(*a, **o) = [a, o]
end

class Passes < Thread
  def initialize(*args, **keywords, &block) = super(*args, **keywords, &block)
end

class Bare < Thread; end

class Implicit < Thread
  def initialize(k: 5, &block) = super
end

BLOCKS = {
  "|k:|" => proc { |k:| k },
  "|k: 1|" => proc { |k: 1| k },
  "|a, k: 1|" => proc { |a, k: 1| [a, k] },
  "|**o|" => proc { |**o| o },
  "|a, **o|" => proc { |a, **o| [a, o] },
  "|**nil|" => proc { |**nil| :ran },
  "|*a|" => proc { |*a| a },
  "|a|" => proc { |a| a },
  "|a, b|" => proc { |a, b| [a, b] },
  "|*a, **o|" => proc { |*a, **o| [a, o] },
  "||" => proc { :ran },
  "->(a, k: 1)" => ->(a, k: 1) { [a, k] },
  "->(k: 1)" => ->(k: 1) { k },
  "->(**o)" => ->(**o) { o },
  ":itself" => :itself.to_proc,
  "->(*a)" => ->(*a) { a },
  "->(a)" => ->(a) { a },
  "optional" => Target.method(:optional).to_proc,
  "rest" => Target.method(:rest).to_proc,
  "both" => Target.method(:both).to_proc,
}

STARTS = {
  "k: 2" => [->(b) { Fiber.new(&b).resume(k: 2) }, ->(b) { Fiber.new(&b).transfer(k: 2) }, ->(t, b) { t.call(k: 2, &b) }],
  "z: 2" => [->(b) { Fiber.new(&b).resume(z: 2) }, ->(b) { Fiber.new(&b).transfer(z: 2) }, ->(t, b) { t.call(z: 2, &b) }],
  "1, k: 2, z: 3" => [->(b) { Fiber.new(&b).resume(1, k: 2, z: 3) }, ->(b) { Fiber.new(&b).transfer(1, k: 2, z: 3) }, ->(t, b) { t.call(1, k: 2, z: 3, &b) }],
  "{k: 2}" => [->(b) { Fiber.new(&b).resume({ k: 2 }) }, ->(b) { Fiber.new(&b).transfer({ k: 2 }) }, ->(t, b) { t.call({ k: 2 }, &b) }],
  "{k: 2}, k: 3" => [->(b) { Fiber.new(&b).resume({ k: 2 }, k: 3) }, ->(b) { Fiber.new(&b).transfer({ k: 2 }, k: 3) }, ->(t, b) { t.call({ k: 2 }, k: 3, &b) }],
  "1, **{}" => [->(b) { Fiber.new(&b).resume(1, **{}) }, ->(b) { Fiber.new(&b).transfer(1, **{}) }, ->(t, b) { t.call(1, **{}, &b) }],
  "a flagged Hash" => [->(b) { Fiber.new(&b).resume(flagged) }, ->(b) { Fiber.new(&b).transfer(flagged) }, ->(t, b) { t.call(flagged, &b) }],
  "*[a flagged Hash]" => [->(b) { Fiber.new(&b).resume(*[flagged]) }, ->(b) { Fiber.new(&b).transfer(*[flagged]) }, ->(t, b) { t.call(*[flagged], &b) }],
}
# Each calls with what it was called with, written out, so that nothing but
# the start is between the call and the block.
THREADS = {
  "Thread.new" => Thread.method(:new), "Thread.start" => Thread.method(:start), "Thread.fork" => Thread.method(:fork),
  "a subclass" => Bare.method(:new), "a subclass's start" => Bare.method(:start), "super" => Passes.method(:new),
}

STARTS.each do |given, (resume, transfer, thread)|
  BLOCKS.each do |name, block|
    show("resume(#{given}) #{name}") { resume.call(block) }
    show("transfer(#{given}) #{name}") { transfer.call(block) }
  end
  next if given.include?("flagged")
  BLOCKS.each do |name, block|
    THREADS.each { |way, start| show("#{way}(#{given}) #{name}") { thread.call(start, block).value } }
  end
end

show("Thread.new(a flagged Hash)") { Thread.new(flagged) { |*a, k: 1| [a, k] }.value }
show("Thread.start(a flagged Hash)") { Thread.start(flagged) { |*a, k: 1| [a, k] }.value }
show("Thread.new(*[a flagged Hash])") { Thread.new(*[flagged]) { |*a, k: 1| [a, k] }.value }
show("a String key") { Fiber.new { |*a, **o| [a, o] }.resume("s" => 1) }
show("a thread's String key") { Thread.new("s" => 1) { |*a, **o| [a, o] }.value }
show("an implicit super") { Implicit.new(k: 7) { |k: 1| k }.value }
show("an implicit super's default") { Implicit.new { |k: 1| k }.value }

# A started Fiber is handed a Hash, which is no longer a call's keywords.
def started = Fiber.new { (x = Fiber.yield) && [x, takes(*[x])] }.tap(&:resume)
show("started, k: 2") { started.resume(k: 2) }
show("started, 1, k: 2") { started.resume(1, k: 2) }
show("started, **{}") { started.resume(**{}) }
show("started, a flagged Hash") { started.resume(flagged) }
show("started, transferred to") do
  root = Fiber.current
  fiber = Fiber.new { takes(*[root.transfer]) }
  fiber.transfer
  fiber.transfer(k: 2)
end
show("the root, transferred to") do
  root = Fiber.current
  takes(*[Fiber.new { root.transfer(k: 2) }.transfer])
end
show("Fiber.yield(k: 2)") { takes(*[Fiber.new { Fiber.yield(k: 2) }.resume]) }

show("a rest parameter's Hash") { Fiber.new { |*a| takes(*a) }.resume(k: 2) }
show("a thread's rest parameter's Hash") { Thread.new(k: 2) { |*a| takes(*a) }.value }
show("the caller's Hash") do
  hash = { k: 2 }
  Fiber.new { |**o| o[:z] = 1 }.resume(**hash)
  Fiber.new { |*a| a[0][:z] = 1 }.resume(**hash)
  Thread.new(**hash) { |*a| a[0][:z] = 1 }.join
  hash
end
show("a ruby2_keywords block") do
  block = proc { |*a| takes(*a) }.ruby2_keywords
  [Fiber.new(&block).resume(k: 2), Thread.new(k: 2, &block).value]
end
ruby2_keywords def delegate(*args, &block) = Fiber.new(&block).resume(*args)
show("a ruby2_keywords method") { delegate(1, k: 2) { |a, k: 1| [a, k] } }
ruby2_keywords def gathered(*args) = args
show("its Array is an Array") { takes(*[gathered(1, k: 2)]) }

show("Yielder#yield(1, k: 2)") { Enumerator.new { |y| y.yield(1, k: 2) }.each { |a, k: 1| break [a, k] } }
show("Yielder#yield(k: 2)") { Enumerator.new { |y| y.yield(k: 2) }.each { |**o| break o } }
show("Yielder#yield(k: 2) |*a|") { Enumerator.new { |y| y.yield(k: 2) }.each { |*a| break takes(*a) } }
show("Yielder#yield(k: 2), next") { takes(*[Enumerator.new { |y| y.yield(k: 2) }.next]) }
