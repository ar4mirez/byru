# What a program can hear of sum, inject and reduce: its own `+` and `coerce`,
# the order a block is called in, what is refused, and an Array that changes.
def try(name)
  got = begin
    yield.inspect
  rescue Exception => e
    "#{e.class}: #{e.message}"
  end
  puts "#{name}: #{got}"
end

class Coin
  attr_reader :value
  def initialize(value) = @value = value
  def +(other)
    puts "  #{inspect} + #{other.inspect}"
    Coin.new(@value + (Coin === other ? other.value : other))
  end
  def coerce(other)
    puts "  #{inspect} coerce #{other.inspect}"
    [Coin.new(other), self]
  end
  def inspect = "Coin(#{@value})"
end

# Answers a number, which numbers are then added to.
class Turn
  def initialize(answer) = @answer = answer
  def +(other)
    puts "  Turn + #{other.inspect}"
    @answer
  end
  def coerce(other)
    puts "  Turn coerce #{other.inspect}"
    [self, other]
  end
  def inspect = "Turn"
end

coins = [Coin.new(1), Coin.new(2), 3]
[coins, [1, 2, Coin.new(3), 4], [0.5, 0.25, Coin.new(3), 4], [1, Turn.new(7), 1, 2],
 [1, Turn.new(0.1), 0.2, 0.3], [0.1, Turn.new(0.1), 0.2, 0.3, 1], [Turn.new(3), 1/2r, 0.25]].each do |list|
  puts list.inspect
  try("sum") { list.sum }
  try("sum(Coin)") { list.sum(Coin.new(10)) }
  try("sum(0.5)") { list.sum(0.5) }
  try("sum {}") { list.sum { |x| puts "  given #{x.inspect}"; x } }
  try("each_entry.sum") { list.each_entry.sum }
  try("each_entry.sum {}") { list.each_entry.sum { |x| puts "  given #{x.inspect}"; x } }
  try("inject(:+)") { list.inject(:+) }
  try("reduce(Coin, :+)") { list.reduce(Coin.new(10), :+) }
end

puts "a block that fails, leaves or answers what cannot be added"
[[1, 2, 3], [0.5, 2, 3]].each do |list|
  [list, list.each_entry].each do |from|
    seen = []
    try("raises") { from.sum { |x| seen << x; x == 2 ? raise("two") : x } }
    try("breaks") { from.sum { |x| seen << x; break :out if x == 2; x } }
    try("nil") { from.sum { |x| seen << x; x == 2 ? nil : x } }
    try("String") { from.sum { |x| seen << x; x == 2 ? "two" : x } }
    p seen
  end
end
try("no method is asked of the block's value") { [1, 2].sum { |x| x.to_s } }
try("a symbol's block") { [-1, 2.5].sum(&:abs) }

puts "an Array that changes"
list = [1, 2, 3, 4]
try("grows") { list.sum { |x| list << 10 if list.size < 7; x } }
list = [1, 2, 3, 4]
try("shrinks") { list.sum { |x| list.clear if x == 2; x } }
class Shrinking
  def initialize(list) = @list = list
  def +(other) = (@list.pop; self)
  def coerce(other) = [self, other]
  def inspect = "Shrinking(#{@list.size})"
end
list = [1, 2, 3, 4, 5, 6]
list[2] = Shrinking.new(list)
try("sum") { list.sum }
list = [1, 2, 3, 4, 5, 6]
list[0] = Shrinking.new(list)
try("inject") { list.inject(:+) }

puts "names"
class Answering
  def method_missing(name, *args) = [name, args]
  def respond_to_missing?(*) = true
end
class Reserved
  def inspect = "Reserved"
  private def add(other) = 1
  private def +(other) = [:private, other]
  protected def join(other) = 2
end
try("method_missing") { [Answering.new, 2].inject(:blend) }
try("method_missing by a String") { [Answering.new, 2].each_entry.inject("blend by name") }
pair = [Reserved.new, 2]
[pair, pair.each_entry].each do |from|
  [:add, "add", :+, :join, :nothing, "never named before"].each do |name|
    try(name.inspect) { from.inject(name) }
  end
  try("sum") { from.sum(Reserved.new) }
end
class Blank < BasicObject
  def +(other) = other
end
try("BasicObject") { [Blank.new, 5].inject(:+) }
try("send is not asked") { o = Object.new; def o.send(*) = :send; def o.public_send(*) = :public_send; def o.+(x) = x; [o, 6].inject(:+) }

puts "arguments"
named = Object.new
def named.to_str = "+"
[[], [1], [1, 2]].each do |list|
  [list, list.each_entry].each do |from|
    try("nil") { from.inject(nil) }
    try("1") { from.inject(1) }
    try("2, nil") { from.inject(2, nil) }
    try("to_str") { from.inject(named) }
    try("2, to_str") { from.reduce(2, named) }
    try("none") { from.inject }
    try("three") { from.inject(1, 2, 3) }
    try("three and a block") { from.reduce(1, 2, 3) { |a, b| a } }
    try("two and a block") { from.inject(3, :+) { |a, b| raise "called" } }
    try("one and a block") { from.inject(3) { |a, b| [a, b] } }
    try("a block") { from.inject { |a, b| [a, b] } }
    try("sum of two") { from.sum(1, 2) }
    try("sum of a Hash") { from.sum(a: 1) }
    try("sum of a Hash {}") { from.sum(a: 1) { |x| x } }
    try("sum of two and a block") { from.sum(1, 2) { |x| x } }
  end
end
$stderr = $stdout
$VERBOSE = true
[[1, 2], [1, 2].each_entry].each { |from| try("warned") { from.inject(3, :+) { |a, b| 0 } } }
$VERBOSE = nil

[:sum, :inject, :reduce].each do |name|
  method = [].method(name)
  p [method.name, method.owner, method.arity, method.parameters]
end

puts "an each of one's own"
class Walked < Array
  def each = [10, 20].each { |x| yield x }
end
class Plain < Array
end
single = [1, 2]
def single.each = yield(7)
[Walked[1, 2], Plain[1, 2], single].each do |list|
  try("sum") { list.sum }
  try("inject(:+)") { list.inject(:+) }
  try("reduce(1, :+)") { list.reduce(1, :+) }
  try("inject {}") { list.inject { |a, b| a * b } }
end

puts "what a backtrace calls them"
def folds(labels) = labels.grep(/inject|reduce/)
class Asking
  def +(other)
    puts "  caller: #{folds(caller_locations.map(&:label)).inspect}"
    self
  end
end
class Listed
  include Enumerable
  def initialize(*items) = @items = items
  def each = @items.each { |x| yield x }
end
module Enumerable
  alias folded inject
  alias reduced reduce
end
class Above < Array
  def reduce(*) = super
end
[[1, nil], Listed.new(1, nil), [1, nil].each_entry, Above[1, nil]].each do |from|
  asking = from.is_a?(Listed) ? Listed.new(Asking.new, 1) : from.is_a?(Above) ? Above[Asking.new, 1] : [Asking.new, 1]
  [:inject, :reduce, :folded, :reduced].each do |name|
    puts "#{from.class}##{name}"
    [[:+], ["+"], [1, :+], [1, "+"], [1, :nothing], [], [3], [1, 2, 3]].each do |given|
      from.public_send(name, *given)
    rescue => e
      puts "  #{given.inspect}: #{e.class} #{folds(e.backtrace_locations.map(&:label)).inspect}"
    end
    begin
      from.public_send(name) { raise "in a block" }
    rescue => e
      puts "  {}: #{folds(e.backtrace_locations.map(&:label)).inspect}"
    end
    asking.public_send(name, :+)
    asking.public_send(name, "+")
  end
end
list = []
p list.method(:inject) == list.method(:reduce)
