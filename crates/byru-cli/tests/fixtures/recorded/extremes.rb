# min, max and minmax, with a count, a block or a key: what each answers, what
# it compares and in which order, and when the block is called.
def show(what)
  got = yield
  puts "#{what} => #{got.inspect}"
rescue Exception => e
  puts "#{what} => #{e.class}: #{e.message}"
end

# Every comparison, as receiver and argument.
class Key
  include Comparable
  attr_reader :v, :name
  LOG = []
  def initialize(v, name = nil) = (@v = v; @name = name)
  def <=>(other) = (LOG << "#{inspect}~#{other.inspect}"; v <=> other.v)
  def inspect = "#{v}#{name}"
end

class Walk
  include Enumerable
  def initialize(*items) = @items = items
  def each
    @items.each { |x| Key::LOG << "each"; got = yield(x); Key::LOG << got.inspect unless got.nil? }
    self
  end
end

def logged(what)
  Key::LOG.clear
  show(what) { yield }
  puts "  #{Key::LOG.join(" ")}"
end

lists = {
  none: [], one: [1], two: [2, 1], equal: [1, 1, 1, 1, 1], up: [1, 2, 3, 4, 5, 6, 7], down: [7, 6, 5, 4, 3, 2, 1],
  ties: [3, 1, 2, 1, 3, 2, 1, 3], odd: [2, 9, 2, 9, 5]
}
lists.each do |name, list|
  keys = list.each_with_index.map { |v, i| Key.new(v, ("a".ord + i).chr) }
  own = Walk.new(*keys)
  block = ->(a, b) { Key::LOG << "b"; a <=> b }
  logged("#{name} min_by") { own.min_by { |k| k } }
  logged("#{name} max_by") { own.max_by { |k| k } }
  logged("#{name} minmax_by") { own.minmax_by { |k| k } }
  logged("#{name} min{}") { own.min(&block) }
  logged("#{name} max{}") { own.max(&block) }
  logged("#{name} minmax{}") { own.minmax(&block) }
  logged("#{name} Array min{}") { keys.min(&block) }
  logged("#{name} Array max{}") { keys.max(&block) }
  logged("#{name} Array minmax{}") { keys.minmax(&block) }
  [0, 1, 2, 3, 7, 20].each do |n|
    logged("#{name} min(#{n})") { own.min(n) }
    logged("#{name} max(#{n})") { own.max(n) }
    logged("#{name} min(#{n}){}") { own.min(n, &block) }
    logged("#{name} max(#{n}){}") { own.max(n, &block) }
    logged("#{name} min_by(#{n})") { own.min_by(n) { |k| k } }
    logged("#{name} max_by(#{n})") { own.max_by(n) { |k| k } }
    logged("#{name} Array min(#{n})") { keys.min(n) }
    logged("#{name} Array max(#{n}){}") { keys.max(n, &block) }
  end
end

# Many shapes, where the order of equal keys shows how it was found.
seed = 7
step = -> { seed = (seed * 1103515245 + 12345) % 2147483648; seed >> 8 }
60.times do |round|
  size = step.() % 40
  range = [2, 5, 1000][round % 3]
  items = Array.new(size) { |i| [step.() % range, i] }
  n = step.() % (size + 3)
  kinds = [->(x) { x[0] }, ->(x) { x[0].to_f }, ->(x) { x[0].to_s }, ->(x) { [x[0]] }, ->(x) { x[0] + 2**64 }, ->(x) { x[0].odd? ? x[0] : x[0].to_f }]
  kind = kinds[round % kinds.size]
  tags = ->(got) { got.nil? ? nil : got.map { |x| x && x[1] } }
  order = ->(a, b) { kind.(a) <=> kind.(b) }
  p [size, n, tags.(items.min_by(n, &kind)), tags.(items.max_by(n, &kind)), tags.(items.min(n, &order)),
     tags.(items.max(n, &order)), tags.([items.min_by(&kind), items.max_by(&kind)]), tags.(items.minmax_by(&kind)),
     tags.(items.minmax(&order)), items.map(&kind).min(n) == items.map(&kind).sort.first(n),
     items.map(&:first).max(n), items.map { |x| x[0].to_s }.max(n)]
end

# A count: how it is converted, when it is refused, and that none is walked for.
class Count
  def initialize(v) = @v = v
  def to_int = (puts("to_int"); @v)
end
counts = { nil: nil, zero: 0, float: 2.9, negative: -1, string: "1", true: true, false: false, object: Count.new(2),
           negative_object: Count.new(-3), large: 2**58, larger: 2**62, big: 2**64,
           nan: Float::NAN, infinite: Float::INFINITY, minus_big: -2**64 }
counts.each do |name, n|
  loud = Class.new { include Enumerable; def each = (puts("walked"); yield(3); yield(1); yield(2)) }.new
  show("min(#{name})") { loud.min(n) }
  show("max(#{name}){}") { loud.max(n) { |a, b| a <=> b } }
  show("min_by(#{name})") { loud.min_by(n) { |x| -x } }
  show("max_by(#{name})") { loud.max_by(n) { |x| -x } }
  show("Array min(#{name})") { [3, 1, 2].min(n) }
  show("Array max(#{name}){}") { [3, 1, 2].max(n) { |a, b| a <=> b } }
  show("Array min_by(#{name})") { [3, 1, 2].min_by(n) { |x| -x } }
  show("Range min(#{name}){}") { (1..3).min(n) { |a, b| b <=> a } }
end
show("arity") { [1].min(1, 2) }
show("arity") { [1].each_entry.min(1, 2) }
show("arity") { [1].min_by(1, 2) { } }
show("arity") { [1].max_by(1, 2) }
show("arity") { [1].minmax_by(1) { } }

# What does not compare, and what an answer of `<=>` is asked.
class Answer
  def initialize(v) = @v = v
  def >(other) = (puts("> #{other}"); @v > other)
  def <(other) = (puts("< #{other}"); @v < other)
end
class Odd
  def initialize(v, kind) = (@v = v; @kind = kind)
  attr_reader :v
  def inspect = "odd#{@v}"
  def <=>(other)
    cmp = @v <=> other.v
    case @kind
    when :nil then nil
    when :float then cmp / 2.0
    when :large then cmp * 2**70
    when :object then Answer.new(cmp)
    when :string then "x"
    end
  end
end
%i[nil float large object string].each do |kind|
  odd = [2, 1, 3, 1].map { |v| Odd.new(v, kind) }
  show("#{kind} min_by") { odd.min_by { |x| x } }
  show("#{kind} max_by") { odd.max_by { |x| x } }
  show("#{kind} minmax_by") { odd.minmax_by { |x| x } }
  show("#{kind} min_by(2)") { odd.min_by(2) { |x| x } }
  show("#{kind} max(2)") { odd.max(2) }
  show("#{kind} min{}") { odd.each_entry.min { |a, b| a <=> b } }
  show("#{kind} max(1){}") { odd.max(1) { |a, b| a <=> b } }
  show("#{kind} minmax{}") { odd.minmax { |a, b| a <=> b } }
end
nan = Float::NAN
[[1, :a], [:a, 1], [1, nil], [nil, 1], [1, "a"], ["a", 1], [1.5, "a"], ["a", 1.5], [true, false], [nan, 1.0], [1.0, nan],
 [nan], [1, 2**70, nil], [nil, 2**70], [nil, 2**62], [nil, 2**62 - 1], [nil, -2**62], [nil, -2**62 - 1], [Object, 3], [1, [2]],
 [[1], ["a"]], [0.0, -0.0], [-0.0, 0.0], [1, 1.0], [1.0, 1]].each do |list|
  show("#{list} min_by") { list.min_by { |x| x } }
  show("#{list} max_by") { list.max_by { |x| x } }
  show("#{list} minmax_by") { list.minmax_by { |x| x } }
  show("#{list} min(1)") { list.min(1) }
  show("#{list} max_by(1)") { list.max_by(1) { |x| x } }
  show("#{list} max{}") { list.each_entry.max { |a, b| a <=> b } }
end

# The collections.
S = Struct.new(:a, :b, :c)
hash = { a: 3, b: 1, c: 2, d: 1 }
require "set"
{ hash: hash, struct: S.new(3, 1, 2), set: Set[3, 1, 2], range: (1..7), letters: ("a".."e"), empty: (3..1),
  enum: [3, 1, 2].each, lazy: [3, 1, 2].lazy.map { |x| x * 2 }, each_with_index: %w[c a b].each_with_index,
  chain: [3, 1].each + [2], hash_index: hash.each_with_index }.each do |name, got|
  show("#{name} min_by") { got.min_by { |x| x.to_s } }
  show("#{name} max_by |a, b|") { got.max_by { |a, b| b.to_s } }
  show("#{name} minmax_by") { got.minmax_by { |x| x.to_s } }
  show("#{name} min_by(2)") { got.min_by(2) { |x| x.to_s } }
  show("#{name} max_by(2)") { got.max_by(2) { |a, b| b.to_s } }
  show("#{name} min(2)") { got.min(2) }
  show("#{name} max(2)") { got.max(2) }
  show("#{name} min(2){}") { got.min(2) { |a, b| b <=> a } }
  show("#{name} minmax{}") { got.minmax { |a, b| b <=> a } }
end
show("endless min_by") { (1..).min_by { |x| break x if x > 5; x } }
show("endless minmax{}") { (1..).minmax { |a, b| b > 9 ? (break b) : a <=> b } }
show("endless minmax") { (1..).minmax }
show("endless min{}") { (1..).min { } }
show("beginless min_by") { (..3).min_by { } }
show("beginless minmax{}") { (..3).minmax { } }

# The enumerator without a block.
%i[min_by max_by minmax_by].each do |name|
  show(name) { [[3, 1, 2].send(name), [3, 1, 2].send(name).size, { a: 1 }.send(name).size, Walk.new(1).send(name).size] }
  show(name) { [3, 1, 2].send(name).with_index { |x, i| -i } }
end
show("min_by(2)") { [[3, 1, 2].min_by(2), [3, 1, 2].min_by(2).size, [3, 1, 2].min_by(2).each { |x| x }] }
show("max_by(nil)") { [[3, 1, 2].max_by(nil), [3, 1, 2].max_by(nil).each { |x| x }] }
show("min_by(-1)") { [3, 1, 2].min_by(-1) }

# Ways in and out of the block.
show("sym") { [%w[bb a ccc].min_by(&:size), %w[bb a ccc].max_by(2, &:size), %w[bb a ccc].minmax_by(&:size)] }
show("lambda") { [[3, 1, 2].min_by(&->(x) { x }), [[1, 2], [0, 3]].max_by(&->(x) { x[1] })] }
show("lambda |a, b|") { [[1, 2], [0, 3]].max_by(&->(a, b) { b }) }
show("method") { [3, -4, 2].max_by(&:abs.to_proc) }
show("it") { [[3, 1, 2].min_by { it }, [[1, 2], [0, 3]].min_by { _1 + _2 }, [[1, 2], [0, 3]].max_by { |a, (b, c), *d| b }] }
%i[min_by max_by minmax_by].each do |name|
  show("#{name} break") { [3, 1, 2].send(name) { |x| break :out if x == 1; x } }
  show("#{name} next") { [3, 1, 2].send(name) { |x| next 5 if x == 1; x } }
  show("#{name} throw") { catch(:t) { [3, 1, 2].send(name) { |x| throw :t, x if x == 1; x } } }
  show("#{name} raise") { [3, 1, 2].send(name) { |x| raise "no" if x == 1; x } }
  show("#{name} return") { ->() { [3, 1, 2].send(name) { |x| return x if x == 1; x } }.() }
end
show("min(2) break") { [3, 1, 2].min(2) { |a, b| break [a, b] } }
show("minmax break") { [3, 1, 2].minmax { |a, b| break [a, b] } }

# Changed by its own block.
show("grows") { a = [3, 1, 2]; [a.min_by { |x| a << 0 if a.size < 6; x }, a] }
show("shrinks") { a = [3, 1, 2, 0]; [a.max_by(2) { |x| a.pop; x }, a] }
show("cleared") { a = [3, 1, 2, 0]; [a.minmax_by { |x| a.clear; x }, a] }
show("compared") { a = [3, 1, 2, 0, 9, 8]; [a.min(1) { |x, y| a.pop; x <=> y }, a] }
show("minmax") { a = [3, 1, 2, 0, 9, 8]; [a.minmax { |x, y| a.pop; x <=> y }, a] }

# What a class of a program's own overrides.
class Doubled < Array
  def each = super { |x| yield(x * -1) }
  def sort(*) = raise("sort")
  def min(*) = raise("min")
  def reverse = raise("reverse")
  def size = raise("size")
end
d = Doubled[3, 1, 2]
show("own each") { [d.min_by { |x| x }, d.max_by(2) { |x| x }, d.minmax_by { |x| x }, d.minmax { |a, b| a <=> b }, d.max, d.max(2)] }
show("class") { [d.max(2).class, d.max_by(2) { |x| x }.class] }
class Backwards < Range
  def each = (yield(5); yield(4); self)
end
show("own each") { b = Backwards.new(1, 3); [b.min_by { |x| x }, b.minmax { |x, y| x <=> y }, b.minmax, b.min(1) { |x, y| x <=> y }] }

# Other threads and Fibers that run meanwhile, and one inside another.
show("threads") do
  3.times.map { |i| Thread.new { (1..50).to_a.min_by(5) { |x| Thread.pass; (x * 7 + i) % 50 } } }.map(&:value)
end
show("fiber") do
  f = Fiber.new { [3, 1, 2].minmax_by { |x| Fiber.yield(x) } }
  got = [f.resume, f.resume(30), f.resume(1)]
  got << f.resume(20)
end
show("nested") { [[3, 1], [2, 5]].min_by { |a| a.max_by { |x| -x } } }
show("next") { e = [3, 1, 2].min_by; [e.next, e.next, e.next] }

# Large, where it is filtered many times.
big = Array.new(3000) { step.() % 500 }
[1, 3, 700, 1500, 2999, 3000, 3001].each do |n|
  ids = big.each_with_index.to_a
  p [n, ids.min_by(n) { |x, _| x }.map(&:last).hash == ids.min_by(n) { |x, _| x }.map(&:last).hash,
     ids.min_by(n) { |x, _| x }.map(&:last).each_with_index.sum { |x, i| x * i }, ids.max_by(n) { |x, _| x.to_f }.map(&:last).each_with_index.sum { |x, i| x * i },
     big.min(n) == big.sort.first(n), big.max(n) == big.sort.reverse.first(n)]
end

# As many as are held at once, and an Array that grows or shrinks while the
# block compares them.
show("full grows") { a = [5, 3, 1, 4, 2, 6, 8, 7]; n = 0; [a.min(2) { |x, y| a << 0 if (n += 1) == 3; x <=> y }, a] }
show("full shrinks") { a = [5, 3, 1, 4, 2, 6, 8, 7]; [a.max(2) { |x, y| a.clear; x <=> y }, a] }
show("not full grows") { a = [5, 3, 1, 4, 2, 6, 7]; n = 0; [a.min(2) { |x, y| a << 0 if (n += 1) == 3; x <=> y }, a] }
