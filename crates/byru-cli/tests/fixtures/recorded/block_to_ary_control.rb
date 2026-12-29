# A `to_ary` a block's parameters ask that does not simply answer: it raises,
# leaves some other way, switches, or changes what is being called.

def one(object) = yield(object)
def having(&body) = Class.new { define_method(:to_ary, &body); def inspect = "having" }.new

puts "== raising"
class Raises
  def to_ary = raise(ArgumentError, "from to_ary")
end
begin
  one(Raises.new) { |a, b| puts "never" }
rescue ArgumentError => e
  puts "rescued #{e.message}", e.backtrace, e.cause.inspect
end
begin
  one(Raises.new) do |a, b|
    puts "never"
  rescue ArgumentError
    puts "not the block's to rescue"
  ensure
    puts "nor its ensure to run"
  end
rescue => e
  puts "outside: #{e.message}"
end
begin
  [Raises.new].each { |a, b| puts "never" }
rescue => e
  puts e.backtrace
end
begin
  Raises.new.tap { |a, b| puts "never" }
rescue => e
  puts e.backtrace
end
begin
  proc { |a, b| puts "never" }.call(Raises.new)
rescue => e
  puts e.backtrace
end
begin
  Fiber.new { |a, b| puts "never" }.resume(Raises.new)
rescue => e
  puts e.backtrace
end
begin
  Thread.new(Raises.new) { |a, b| Thread.current.report_on_exception = false }.tap { |t| t.report_on_exception = false }.join
rescue => e
  puts e.message
end
begin
  one(having { 5 }) { |a, b| puts "never" }
rescue TypeError => e
  puts e.class, e.backtrace
end
begin
  one(having { [1, 2] }) { |a, b, k:| puts "never" }
rescue ArgumentError => e
  puts e.message
end
p((one(Raises.new) { |a, b| } rescue $!.message))
p $!

puts "== where it was called from"
class Where
  def to_ary = ($where = caller; $here = caller_locations(1, 1).map(&:lineno); [1, __method__])
end
one(Where.new) { |a, b| p b }
puts $where
p $here
[Where.new].each { |a, b| p b }
puts $where
[[Where.new]].each { |list| list.map { |a, b| p b } }
puts $where
Where.new.tap { |a, b| p b }
puts $where

puts "== leaving"
def finds = one(having { throw :done, :thrown }) { |a, b| puts "never" }
p catch(:done) { finds; :not }
def returns
  one(having { [1, 2] }) { |a, b| return [a, b] }
  :not
end
p returns
p one(having { [1, 2] }) { |a, b| break [b, a] }
p one(having { [1, 2] }) { |a, b| next [b, a] }
p having { throw self, :caught }.then { |o| catch(o) { |a, b| :body } }
class Yields
  def to_ary = [yields { |a, b| [a, b] }, 2]
  def yields = yield([3, 4])
end
p one(Yields.new) { |a, b| [a, b] }
class Breaks
  def to_ary = [[1, 2, 3].each { |x| break x * 10 if x == 2 }, [5, 6].each { |x| next }]
end
p one(Breaks.new) { |a, b| [a, b] }
class Again
  def initialize(depth) = @depth = depth
  def to_ary = @depth.zero? ? [:bottom, 0] : [one(Again.new(@depth - 1)) { |a, b| [a, b] }, @depth]
end
p one(Again.new(4)) { |a, b| [a, b] }
def retried
  tries = 0
  begin
    one(having { (tries += 1) < 3 ? raise("again") : [tries, :ok] }) { |a, b| [a, b] }
  rescue
    retry
  end
end
p retried
def ensures
  one(having { throw :out, 1 }) { |a, b| }
ensure
  puts "ensure ran"
end
p catch(:out) { ensures }
class Forever
  def to_ary = one(self) { |a, b| }
end
begin
  one(Forever.new) { |a, b| }
rescue SystemStackError => e
  puts e.message
end
begin
  one(having { exit(3) }) { |a, b| puts "never" }
rescue SystemExit => e
  p e.status
end

puts "== switching"
fiber = Fiber.new do
  one(having { [Fiber.yield(:asked), 2] }) { |a, b| [a, b] }
end
p fiber.resume, fiber.resume(:back)
fiber = Fiber.new { |a, b| [a, b, Fiber.yield(:body)] }
p fiber.resume(having { [Fiber.yield(:asked), 2] }), fiber.resume(:back), fiber.resume(:end)
list = Enumerator.new { |y| one(having { y << :inside; [1, 2] }) { |a, b| y << a << b } }
p list.next, list.next, list.next
queue = Queue.new
thread = Thread.new { one(having { [queue.pop, 2] }) { |a, b| [a, b] } }
queue << :popped
p thread.value
p 4.times.map { |i| Thread.new { one(having { Thread.pass; [i, i] }) { |a, b| a + b } } }.map(&:value)

puts "== changing things"
class Changes
  def to_ary
    Changes.class_eval { def to_ary = [:second, 2] }
    [:first, 1]
  end
end
p one(Changes.new) { |a, b| [a, b] }, one(Changes.new) { |a, b| [a, b] }
items = [1, 2, 3]
p one(having { items }) { |a, *b| items.clear; [a, b] }
class Later; end
later = Later.new
3.times do |i|
  p one(later) { |a, b| [a.equal?(later), b] }
  Later.class_eval { def to_ary = [:defined, 1] } if i == 0
  Later.class_eval { remove_method :to_ary } if i == 1
end
module Spreads; def to_ary = [:mixed, 1]; end
p one(later) { |a, b| [a.equal?(later), b] }
Later.include(Spreads)
p one(later) { |a, b| [a, b] }
class Plain; end
plain = Plain.new
p one(plain) { |a, b| [a.equal?(plain), b] }
class Object; def to_ary = instance_of?(Plain) ? [:object, 1] : nil; end
p one(plain) { |a, b| [a, b] }, one(5) { |a, b| [a, b] }, one(nil) { |a, b| [a, b] }
class Object; remove_method :to_ary; end
p one(plain) { |a, b| [a.equal?(plain), b] }

puts "== what is seen"
"outer" =~ /(out)/
one(having { "inner" =~ /(inn)/; [$1, 2] }) { |a, b| p [a, b, $1] }
p $1
begin
  raise "first"
rescue
  one(having { [$!.message, 2] }) { |a, b| p [a, b, $!.message] }
end
x = 10
one(having { x += 1; [x, binding.local_variables.include?(:x)] }) { |a, b| y = 5; p [a, b, x, binding.local_variables.first(3)] }
def blockless = one(having { [block_given?, 2] }) { |a, b| [a, b, block_given?] }
p blockless { }
counter = one(having { [1, 2] }) { |a, b| -> { [a += 1, b] } }
p counter.call, counter.call
p one(having { [1, 2] }) { |a, b| [1].map { |c| [a, b, c] } }
p one(having { [1, 2] }) { |a, b| eval("[a, b]") }
p one(having { [1, 2] }) { |a, b| binding.local_variable_get(:b) }
class Super
  def m(*args) = [:super, args]
end
class Below < Super
  def m(object) = one(object) { |a, b| super(a, b) }
end
p Below.new.m(having { [1, 2] })
lines = []
trace = TracePoint.new(:line) { |event| lines << event.lineno - __LINE__ if event.path == __FILE__ }
trace.enable
one(having { [1, 2] }) do |a, b|
  while a
    a = nil
  end
end
trace.disable
p lines
total = 0
2000.times { |i| one(having { [i, 1] }) { |a, b| total += a + b } }
p total
