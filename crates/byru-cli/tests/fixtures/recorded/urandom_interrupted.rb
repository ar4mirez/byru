# A long `Random.urandom` met by a raise, a signal, a `Timeout` and a kill.
# Where each is met is the engine's own, so what is printed is what holds
# wherever it was.
require "timeout"

SIZE = 20_000_000

def whole?(bytes)
  bytes.instance_of?(String) && bytes.bytesize == SIZE && !bytes.frozen? &&
    bytes.encoding == Encoding::BINARY &&
    (0...SIZE).step(65_536).none? { |at| bytes.byteslice(at, 64).count("\0") > 32 }
end

def endless(wholes)
  wholes << whole?(Random.urandom(SIZE)) while true
end

puts "-- raise"
wholes = []
thread = Thread.new do
  endless(wholes)
rescue => error
  [error.class, error.message]
end
sleep 0.01 while wholes.empty?
thread.raise(IOError, "enough")
p thread.value, wholes.all?

puts "-- kill"
wholes = []
ensured = false
thread = Thread.new do
  endless(wholes)
ensure
  ensured = true
end
sleep 0.01 while wholes.empty?
thread.kill
p thread.join.equal?(thread), thread.status, ensured, wholes.all?

puts "-- timeout"
wholes = []
begin
  Timeout.timeout(0.3) { endless(wholes) }
rescue Timeout::Error => error
  p error.class, wholes.all?
end

puts "-- a handler that returns"
handled = 0
inside = []
before = trap(:USR1) do
  handled += 1
  inside << Random.urandom(24)
end
pid = Process.pid
child = fork do
  10.times do
    sleep 0.01
    Process.kill(:USR1, pid)
  end
  exit!(0)
end
wholes = []
wholes << whole?(Random.urandom(SIZE)) until Process.wait(child, Process::WNOHANG)
p wholes.all?, handled.between?(1, 10), inside.uniq.size == handled, inside.map(&:bytesize).uniq

puts "-- a handler that raises"
trap(:USR1) { raise "from the handler" }
child = fork do
  sleep 0.05
  Process.kill(:USR1, pid)
  exit!(0)
end
begin
  endless([])
rescue => error
  p error.class, error.message
end
Process.wait(child)
trap(:USR1, before || "DEFAULT")
p Random.urandom(16).bytesize
