# sort, sort!, sort_by, min, max and minmax of values whose order the engine
# knows itself: numbers, Strings, Symbols, and Arrays of them. The answer, and
# which object it is where several are equal.
NAN = Float::NAN
INF = Float::INFINITY
BIG = 2**70

def try
  @failed = false
  yield
rescue => e
  @failed = true
  "#{e.class}: #{e.message}"
end

# What an answer holds, each element with its first place in the list.
def show(list, got)
  return got if @failed
  place = ->(x) { list.index { |y| y.equal?(x) } }
  Array === got && !place.(got) ? got.map { |x| [x, place.(x)] }.inspect : [got, place.(got)].inspect
end

def all(name, list)
  puts "#{name}: #{list.inspect}"
  puts "  sort #{show(list, try { list.sort })}"
  puts "  sort! #{show(list, try { copy = list.dup; copy.sort!.equal?(copy) ? copy : "another" })}"
  # Equal keys are not promised an order: the keys are, and that each item is there.
  # Nor which two a failure names.
  keyed = try { list.each_with_index.sort_by { |x, _| x }.then { |r| [r.each_cons(2).map { |a, b| a[0] <=> b[0] }, r.map(&:last).sort] } }
  puts "  sort_by #{@failed ? "fails" : keyed}"
  [:min, :max].each do |name|
    puts "  #{name} #{show(list, try { list.__send__(name) })}"
    [0, 1, 2, list.size, list.size + 3].uniq.each { |n| puts "  #{name}(#{n}) #{show(list, try { list.__send__(name, n) })}" }
  end
  puts "  minmax #{show(list, try { list.minmax })}"
end

all "none", []
all "one", [1.5]
all "one nil", [nil]
all "two", [2.5, 1.5]
all "fixnums", [5, 3, -9, 1, 7, 3, 0, 12, -1, 4, 4, 8]
all "floats", [2.5, -1.5, 1e300, -1e300, 5e-324, 0.5, 2.5, 1e-300]
all "zeros", [0.0, -0.0, 0, -0.0, 0.0]
all "negative zero first", [-0.0, 0.0, 1.0]
all "one and 1.0", [1, 1.0, 1, 1.0, 0]
all "1.0 and one", [1.0, 1, 2, 2.0]
all "large", [BIG, -BIG, BIG + 1, 256**9, -(256**9), BIG - 1, 2**62, 2**62 - 1, -2**62, -2**62 - 1, 2**64, 0]
all "large and equal", [BIG, 2**70, 1, 2**70]
all "past 2**53", [2**53 + 1, 2.0**53, 2**53, 2**54 + 1, 2.0**54, -2**53 - 1, -(2.0**53)]
all "large and floats", [BIG + 1, BIG.to_f, BIG, BIG - 1, -BIG.to_f, -BIG - 1, 1.5]
all "infinite", [BIG, INF, 10**400, -INF, -(10**400), 1e308, INF]
all "NaN", [NAN]
all "NaN first", [NAN, 1.0]
all "NaN last", [1.0, NAN]
all "NaN and NaN", [NAN, NAN]
all "NaN and 1", [1, NAN]
all "strings", %w[b a ab abc b] + ["", "a\0", "é", "z", "b"]
all "broken", ["\xff", "é", "\xc3", "a", "\xff"]
all "encodings", ["é", "é".b, "a", "a".b, "é".dup.force_encoding("ISO-8859-1"), "a".encode("US-ASCII"), "é"]
all "wide", ["ab".encode("UTF-16LE"), "a\0b\0", "ab".encode("UTF-16LE"), ""]
all "symbols", [:b, :a, :ab, :"", :é, :"a b", :b, :Z]
all "symbols in encodings", [:é, "é".b.to_sym, "é".dup.force_encoding("ISO-8859-1").to_sym, :a]
all "pairs", [[2, "b"], [1, "z"], [2, "a"], [1, "z"], [1], [], [2, "b", 0]]
all "pairs of all", [[:b, 1.5, BIG], [:a, 2, 1.0], [:b, 1.5, 3], [:a, 2.0, 1]]
all "pairs that do not meet", [[1, nil], [2, "x"], [3, 4]]
all "pairs that do", [[1, nil], [1, "x"]]
all "pairs with NaN", [[1, NAN], [2, NAN]]
all "pairs and one", [[1, 2], 1]
all "deep", [[[2]], [[1]], [[1, 3]]]
me = [1]
me << me
all "one that holds itself", [me, [1, 2]] rescue p $!.class
all "nil last", [1, nil]
all "nil first", [nil, 1.5]
all "a String and a Symbol", ["a", :a]
all "a number and a String", [1.5, "a"]
all "a Rational", [1.5, 1r, 2]
all "objects", [Object, 1]

class Name < String; end
class Backwards < String
  def <=>(other) = -super
end
all "a subclass", [Name.new("b"), "a", Name.new("a")]
all "a subclass with its own", [Backwards.new("b"), Backwards.new("a"), Backwards.new("c")]
odd = "m".dup
def odd.<=>(other) = -1
all "a singleton method", ["z", odd, "a"]
class Row < Array
  def <=>(other) = -super
end
all "rows", [Row[1], Row[2], Row[3]]

class Worth
  attr_reader :n
  def initialize(n) = @n = n
  def coerce(other) = [other, @n]
  def inspect = "w#{@n}"
end
all "coerce", [1.5, Worth.new(2)]
p 3.5 <=> Worth.new(4), BIG <=> Worth.new(4), 1 <=> Worth.new(0)

# The receiver: frozen, of a subclass, sharing its elements with another.
p try { [2.5, 1.5].freeze.sort! }, try { [].freeze.sort! }, [2.5, 1.5].freeze.sort.frozen?
p Row[2.5, 1.5].sort.class, Row[2.5, 1.5].min(1).class, Row[2.5, 1.5].sort!.class
base = Array.new(40) { |i| (i * 7 % 40) / 2.0 }
part = base[10, 20]
part.sort!
p base[10, 4], part.first(4), base[30..].max, base.drop(30).min(2), base.sort!.first(3)
shifted = [9.5, 3.5, 1.5, 2.5]
shifted.shift
p shifted.sort, shifted.max, shifted.min(2)
single = [3.5, 1.5]
def single.hello = 1
p single.sort, single.min, single.max(1), single.sort_by { |x| -x }

# The count.
count = Object.new
def count.to_int = 2
p [3.5, 1.5, 2.5].min(count), [3.5, 1.5, 2.5].max(1.9), [3.5, 1.5].min(nil)
p try { [3.5].min(-1) }, try { [3.5].max("2") }, try { [3.5].min(2**70) }, try { [3.5].min(2**61) }
emptied = [3.5, 1.5, 2.5]
changing = Object.new
changing.define_singleton_method(:to_int) { emptied.clear; 2 }
p emptied.min(changing)
long = Array.new(200) { |i| (i * 37 % 50).to_s }
[1, 3, 49, 50, 51, 199].each { |n| p [long.min(n), long.max(n)].map { |r| r.map { |x| long.index { |y| y.equal?(x) } } } }

# With a block, and sort_by with more keys than one.
p [2.5, 1.5, 3.5].sort { |a, b| b <=> a }, [2.5, 1.5].min { |a, b| b <=> a }, [2.5, 1.5].minmax { |a, b| b <=> a }
words = %w[pear fig apple kiwi date]
p words.sort_by { |w| [w.size, w] }, words.sort_by { |w| [-w.size, w.to_sym] }, words.sort_by { |w| w.size / 2.0 }
p words.sort_by!(&:to_sym), (1..5).sort_by { |x| -x / 2.0 }, { b: 2.5, a: 1.5 }.sort, { b: 2.5, a: 1.5 }.min
p [2.5, 1.5].each.sort, [2.5, 1.5].each.minmax, Struct.new(:a, :b).new(2.5, 1).sort

# `<=>` itself.
ones = [0, 1, -3, 1.0, -0.0, 2.5, 2**53 + 1, 2.0**53, BIG, -BIG, BIG + 1, BIG.to_f, INF, -INF, NAN, nil, "a", :a, [1], 1r, 1i]
ones.each { |a| puts "#{a.inspect}: #{ones.map { |b| (a <=> b).inspect }.join(" ")}" }
p [1, 2] <=> [1, 2, 3], [1, NAN] <=> [1, NAN], ones <=> ones, [] <=> [], [] <=> nil, ["a"] <=> ["a".b], [1, [2]] <=> [1, [3]]
p (:a <=> "a"), (:a <=> :a), (:b <=> :a), (:a <=> nil), :a.method(:<=>).arity
p [1, 1.5, "a", :a, []].map { |x| x.method(:<=>).then { |m| [m.owner, m.arity, m.parameters] } }
p [1, 1.5, "a", :a, []].map { |x| [try { x.<=>() }, try { x.<=>(1, 2) }] }
endless = Object.new
def endless.infinite? = 1
p INF <=> endless, -INF <=> endless, INF <=> Object.new, 1.5 <=> endless

# The frames a failure is raised in are the methods that were called.
class Refuses
  def coerce(other) = raise("no")
end

def frames
  yield
rescue => e
  p e.class, e.backtrace_locations.map(&:label)
end

frames { 1.5 <=> Refuses.new }
frames { [3, nil].min }
frames { [3, nil].max }
frames { [3, "a"].max(1) }
frames { [1, 2].min(-1) }
frames { [1, 2].max(Object.new) }
frames { [1, 2].min(1, 2) }
