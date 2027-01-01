# A Fiber that ends after a `transfer` gives control back in its own thread,
# whatever Fibers the other threads are in: with a value, with an exception, and
# when its block could not be given its arguments.

TAKES = lambda { |a| a }

def show(name)
  result = begin
    yield
  rescue Exception => e
    [e.class, e.message]
  end
  puts "#{name}: #{result.inspect}"
end

def error
  yield
rescue Exception => e
  [e.class, e.message]
end

def transfers(name)
  show("#{name}, a value") do
    to = Fiber.new { 7 }
    Fiber.new { [to.transfer] }.resume
  end
  show("#{name}, an exception") do
    to = Fiber.new { raise "out" }
    Fiber.new { [error { to.transfer }] }.resume
  end
  show("#{name}, an exception not rescued") do
    to = Fiber.new { raise "out" }
    Fiber.new { to.transfer }.resume
  end
  show("#{name}, no arguments") do
    to = Fiber.new(&TAKES)
    Fiber.new { [error { to.transfer }] }.resume
  end
  show("#{name}, no arguments and not rescued") do
    to = Fiber.new(&TAKES)
    Fiber.new { to.transfer }.resume
  end
  show("#{name}, two fibers deep") do
    to = Fiber.new { 7 }
    Fiber.new { [Fiber.new { [to.transfer] }.resume] }.resume
  end
  show("#{name}, from the root") { Fiber.new { 7 }.transfer }
  show("#{name}, no arguments from the root") { Fiber.new(&TAKES).transfer }
end

def beside(name, body)
  queue = Queue.new
  thread = Thread.new { body.call(queue) }
  Thread.pass until thread.status == "sleep"
  transfers(name)
  queue << :woken
  show("#{name}, the other thread") { thread.value }
end

RESUMED = lambda { |queue| [Fiber.new { [queue.pop] }.resume] }
TRANSFERRED = lambda do |queue|
  to = Fiber.new { [queue.pop] }
  [Fiber.new { [:back, to.transfer] }.resume]
end
RAISES = lambda do |queue|
  to = Fiber.new { raise queue.pop.to_s }
  [Fiber.new { [:back, error { to.transfer }] }.resume]
end

beside("beside a resumed fiber", RESUMED)
beside("beside a transferred fiber", TRANSFERRED)
beside("beside one that will raise", RAISES)

show("in a thread, beside the main one in a fiber") do
  Fiber.new do
    Thread.new do
      to = Fiber.new { 7 }
      [Fiber.new { [to.transfer] }.resume, Fiber.new { [error { Fiber.new(&TAKES).transfer }] }.resume]
    end.value
  end.resume
end

left = []
Thread.new do
  left << Fiber.new { Fiber.yield(1) }
  left << Fiber.new { left[2].transfer }
  left << Fiber.new { Thread.exit }
  left[0].resume
  left[1].resume
end.join
transfers("after a thread that exited")

[RESUMED, TRANSFERRED].each do |body|
  thread = Thread.new { body.call(Queue.new) }
  Thread.pass until thread.status == "sleep"
  thread.kill.join
end
transfers("after threads that were killed")
