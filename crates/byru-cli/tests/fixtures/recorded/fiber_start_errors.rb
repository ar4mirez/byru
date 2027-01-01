# A Fiber whose block cannot be given its arguments: the error is raised where
# `resume` or `transfer` was called, and the Fiber is over.

TAKES = lambda { |a|
  a }

def lines(error) = error.backtrace.map { |line| line[/\w+\.rb:\d+:in .*/] }

def show(name)
  result = begin
    yield.inspect
  rescue Exception => e
    "#{e.class}: #{e.message} #{lines(e)} cause=#{e.cause.inspect}"
  end
  puts "#{name}: #{result}"
end

def error
  yield
rescue Exception => e
  [e.class, e.message]
end

class Taker
  def self.two(a, b) = [a, b]

  def made = lambda { |a, b:| [a, b] }
end

show("too few") { Fiber.new(&TAKES).resume }
show("too many") { Fiber.new(&TAKES).resume(1, 2) }
show("in a method") { Fiber.new(&Taker.new.made).resume(1) }
show("a missing keyword") { Fiber.new(&lambda { |k:| k }).resume }
show("a proc's missing keyword") { Fiber.new { |k:| k }.resume }
show("an unknown keyword") { Fiber.new { |k: 1| k }.resume(z: 2) }
show("keywords refused") { error { Fiber.new { |**nil| 1 }.resume(z: 2) } }
show("transfer") { Fiber.new(&TAKES).transfer }
show("blocking") { Fiber.new(blocking: true, &TAKES).resume }
show("a method") { error { Fiber.new(&Taker.method(:two)).resume(1) } }
show("right") { Fiber.new(&TAKES).resume(1) }

show("the cause") do
  raise "first"
rescue RuntimeError
  Fiber.new(&TAKES).resume
end
show("$! after") do
  raise "first"
rescue RuntimeError
  error { Fiber.new(&TAKES).resume }
  $!.message
end
show("ensure and rescue") do
  log = []
  begin
    begin
      Fiber.new(&TAKES).resume
    ensure
      log << :ensure
    end
  rescue ArgumentError
    log << :rescue
  end
  log
end

show("its state") do
  fiber = Fiber.new(&TAKES)
  before = fiber.alive?
  error { fiber.resume }
  [before, fiber.alive?, error { fiber.resume(1) }, error { fiber.raise("x") }, fiber.kill.equal?(fiber)]
end
show("its state after transfer") do
  fiber = Fiber.new(&TAKES)
  error { fiber.transfer }
  [fiber.alive?, error { fiber.resume(1) }]
end
show("the current fiber") do
  root = Fiber.current
  error { Fiber.new(&TAKES).resume }
  Fiber.current.equal?(root)
end

show("in a fiber") { Fiber.new { error { Fiber.new(&TAKES).resume } }.resume }
show("out of two") { Fiber.new { Fiber.new(&TAKES).resume }.resume }
show("the outer goes on") do
  fiber = Fiber.new do
    error { Fiber.new(&TAKES).resume }
    Fiber.yield(1)
    2
  end
  [fiber.resume, fiber.resume, fiber.alive?]
end
show("transferred to in a resumed fiber") { Fiber.new { error { Fiber.new(&TAKES).transfer } }.resume }
show("transferred to in a transferred fiber") { Fiber.new { error { Fiber.new(&TAKES).transfer } }.transfer }
show("transferred to two fibers deep") do
  Fiber.new { Fiber.new { error { Fiber.new(&TAKES).transfer } }.resume }.resume
end
show("a right one two fibers deep") { Fiber.new { Fiber.new { [Fiber.new { 7 }.transfer] }.resume }.resume }
show("then another") { error { Fiber.new(&TAKES).resume } && Fiber.new { |a| a }.resume(3) }

show("in a thread") { Thread.new { error { Fiber.new(&TAKES).resume } }.value }
show("out of a thread") do
  thread = Thread.new do
    Thread.current.report_on_exception = false
    Fiber.new(&TAKES).resume
  end
  thread.value
end
show("out of an external enumerator") do
  each = Object.new
  def each.each(&block) = Fiber.new(&lambda { |a| a }).resume
  error { each.to_enum.next }
end
show("many") do
  count = 0
  500.times do |i|
    Fiber.new(&TAKES).resume
  rescue ArgumentError
    count += 1
    GC.start if i % 100 == 0
  end
  count
end
