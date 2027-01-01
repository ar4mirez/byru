# The ways an `each` can reach the block a method of Enumerable hands it, the
# ways a program's block can leave, and what becomes of an Array it was given.
def show
  puts "  #{yield.inspect}"
rescue LocalJumpError => e
  puts "  #{e.class}"
rescue StandardError => e
  puts "  #{e.class}: #{e.message.lines.first&.chomp}"
end

class Way
  include Enumerable
  attr_reader :back, :block

  def initialize(way)
    @way = way
    @back = []
  end

  def all = @back << yield(1) << yield(2, 3) << yield << yield([4, 5])

  ruby2_keywords def flagged(*values) = @back << yield(*values) << yield(values.last)

  def each(&block)
    @block = block
    case @way
    when :call then @back << block.call(1) << block.call(2, 3) << block.call << block.call([4, 5])
    when :others then @back << block.(1) << block[2, 3] << block.yield << (block === [4, 5])
    when :pass then all(&block)
    when :splat then @back << yield(*[1]) << yield(*[2, 3]) << yield(*[]) << yield(*[[4, 5]])
    when :call_splat then @back << block.call(*[1]) << block.call(*[2, 3]) << block.call(*[]) << block.call(*[[4, 5]])
    when :thread then Thread.new { Thread.current.report_on_exception = false; all(&block) }.join
    when :fiber then Fiber.new { all(&block) }.resume
    when :array then @back << [1, [2, 3], nil, [4, 5]].each(&block)
    when :hash then @back << { 1 => 2, 3 => [4, 5] }.each(&block).size
    when :range then @back << (1..3).each(&block)
    when :index then @back << [5, 6].each_with_index(&block)
    when :exec then @back << instance_exec(1, &block) << instance_exec(2, 3, &block) << instance_exec([4, 5], &block)
    when :define
      define_singleton_method(:defined, &block)
      @back << defined(1) << defined(2, 3) << defined << defined([4, 5]) << defined(k: 1)
    when :compose then @back << (block << ->(x) { x }).call(1)
    when :yielder
      @back << Enumerator.new { |y| y << 1 << [4, 5]; y.yield 2, 3; y.yield; y.yield 6, k: 7; 9 }.each(&block)
    when :long
      many = (1..40).to_a
      @back << yield(*many) << yield(*many[0, 16]) << yield(*many[0, 17])
    when :keywords
      h = { k: 1 }
      @back << yield(**h) << yield(1, **h) << yield(**{}) << yield(1, **{}) << yield(h)
    when :flagged
      flagged(1, k: 2, &block)
      flagged(k: 2, &block)
    when :big then @back << yield(2**70) << yield(1.5) << yield("s") << yield(:y)
    end
    :done
  end
end

WAYS = %i[call others pass splat call_splat thread fiber array hash range index exec define compose yielder long keywords flagged big]
CALLS = {
  map: ->(w) { w.map { |*a| a } }, map_one: ->(w) { w.map { |a| a } }, map_two: ->(w) { w.map { |a, b| [a, b] } },
  map_keywords: ->(w) { w.map { |*a, **k| [a, k] } }, map_itself: ->(w) { w.map(&:itself) }, map_lambda: ->(w) { w.map(&->(*a) { a }) },
  select: ->(w) { w.select { |a| a } }, select_two: ->(w) { w.select { |_, b| b } }, to_a: ->(w) { w.to_a },
  each_entry: ->(w) { r = []; w.each_entry { |a| r << a }; r }, each_slice: ->(w) { w.each_slice(2).to_a },
  each_with_index: ->(w) { r = []; w.each_with_index { |*a| r << a }; r }, each_with_object: ->(w) { w.each_with_object([]) { |x, m| m << x } },
  inject: ->(w) { w.inject { |a, b| [a, b] } }, group_by: ->(w) { w.group_by { |a| Array === a } }, uniq: ->(w) { w.uniq { |*a| a } },
  flat_map: ->(w) { w.flat_map { |*a| a } }, count: ->(w) { w.count }, count_block: ->(w) { w.count { |_, b| b } },
  partition: ->(w) { w.partition { |_, b| b } }, chunk: ->(w) { w.chunk { |x| Array === x }.to_a }
}
# A block that leaves from another thread, a Fiber or a method is not one the
# two agree on the message, or the end, of.
LEAVES = {
  first: ->(w) { w.first(2) }, first_one: ->(w) { w.first }, find: ->(w) { w.find { |a| Array === a } },
  take_while: ->(w) { w.take_while { |*a| a.size == 1 } }, any: ->(w) { w.any? { |_, b| b } }, all: ->(w) { w.all? { |a, _| a } }
}
# What `each` gets back from these is not what it gets in CRuby, or is not
# asked.
ANSWERS = {
  to_h: ->(w) { w.to_h { |*a| [a, a.size] } }, zip: ->(w) { w.zip(w) }, array_zip: ->(w) { [7, 8, 9].zip(w) },
  lazy: ->(w) { w.lazy.map { |*a| a }.select { |a| a }.to_a }, lazy_first: ->(w) { w.lazy.reject { |_, b| b }.first(2) },
  with_index: ->(w) { w.to_enum.with_index(1).to_a }, with_object: ->(w) { w.to_enum.with_object(:m).to_a },
  next: ->(w) { e = w.to_enum; [e.next, e.next_values] }, chain: ->(w) { (w.to_enum + [9]).map { |*a| a } }
}
WAYS.each do |way|
  CALLS.each do |name, call|
    w = Way.new(way)
    puts "#{way} #{name}"
    show { call.(w) }
    show { w.back }
  end
  LEAVES.each { |name, call| puts "#{way} #{name}"; show { call.(Way.new(way)) } } unless way == :define
  ANSWERS.each { |name, call| puts "#{way} #{name}"; show { call.(Way.new(way)) } }
end

puts "the block itself"
%i[select to_a inject first each_with_index count any? group_by].each do |name|
  w = Way.new(:call)
  w.__send__(name) { |a| a }
  puts "#{name} #{w.block.arity} #{w.block.parameters} #{w.block.lambda?}"
end

puts "after the method ended"
w = Way.new(:none)
values = w.to_a
show { w.block.call(1); w.block.call(2, 3); w.block.call; values }
values = w.map { |*a| a << 9 }
show { w.block.call(1); w.block.call(2, 3); w.block.call([4]); values }
w.first
show { w.block.call(1) }
w.find { true }
show { w.block.call(1) }

puts "leaving"
def own = Way.new(:call)
show { own.map { |a| break a } }
show { own.map { |a, b| break [a, b] if b } }
show { own.map { |a| next 5 if a; 6 } }
show { n = 0; own.map { |a| n += 1; redo if n == 2; [a, n] } }
show { catch(:x) { own.select { |a| throw :x, a } } }
def returns = own.group_by { |a| return [:returned, a] }
show { returns }
show { own.map { |a, b| raise ArgumentError, "at #{a} #{b}" if b; 1 } }
show { own.inject { |a, b| break [a, b] if b.nil?; b } }
show { own.each_slice(2) { |a| break a } }
show { own.to_enum.with_index { |a, i| break [a, i] if i == 1 } }
show { own.map(&->(a) { a }) }
show { own.map(&->(a, b) { [a, b] }) }

puts "an Array a method passed on"
show { kept = []; own.select { |a| kept << a }; kept[1] << 6; kept }
show { kept = own.to_a.each(&:freeze); kept.map(&:frozen?) }
show { own.partition { |a| a.clear if Array === a } }
class Same
  include Enumerable
  def initialize(array) = @array = array
  def each = (yield @array; yield(*@array); yield(*@array))
end
show { a = [1, 2]; r = Same.new(a).to_a; r[1] << 3; [r, a, r[0].equal?(a), r[1].equal?(r[2])] }
show { a = [1, 2]; r = Same.new(a).map { |*b| a << b.size if a.size < 5; b }; [r, a] }

puts "another each"
class OwnArray < Array; def each = (yield 1, 2; yield 3); end
class OwnRange < Range; def each = (yield 1, 2; yield 3); end
class OwnHash < Hash; def each = (yield 1, 2; yield 3); end
show { OwnArray.new([7]).each_slice(1).to_a }
show { OwnArray.new([7]).each_with_object([]) { |a, m| m << a } }
show { OwnRange.new(7, 8).map { |a, b| [a, b] } }
show { OwnRange.new(7, 8).select { |a, _| a } }
show { OwnHash[7, 8].inject { |a, b| [a, b] } }
show { OwnHash[7, 8].each_with_index.to_a }

puts "enumerators"
show { [own.map.size, [1, 2].each_slice(2).size, (1..5).each_cons(2).size, { 1 => 2 }.map.size, (1..3).lazy.map { 1 }.size] }
show { own.map.with_index { |a, i| [a, i] } }
show { own.select.with_index { |_, i| i.odd? } }
show { own.each_with_index.with_index(3).to_a }
show { own.map.with_index(1).with_object([]) { |(a, i), m| m << [a, i] } }

puts "threads, Ractors and collections"
class Strings
  include Enumerable
  def each
    yield "a#{1}"
    yield "b#{1}", "c#{1}"
    yield(*["d#{1}", "e#{1}", ["f#{1}"]])
    yield
  end
end
def round
  s = Strings.new
  [s.map { |*a| a.map(&:to_s) }, s.select { |a, _| a }, s.inject { |a, b| [a, b.to_s] }, s.group_by { |a| a.class.to_s }, s.each_slice(3).to_a,
   s.each_cons(2).to_a, [1, 2, 3, 4].zip(s), s.to_enum.with_index.to_a, s.lazy.select { |a| a }.first(2), s.flat_map { |*a| a + ["z#{1}"] }]
end
expected = round
show { expected }
if GC.respond_to?(:stress=)
  GC.stress = true
  stressed = round
  GC.stress = false
  show { stressed == expected }
end
show { 4.times.map { Thread.new { 10.times.map { Strings.new.map { |*a| Thread.pass; a } }.uniq.size } }.map(&:value) }
show { Ractor.new { Strings.new.map { |*a| a } }.value }

def deep(n) = own.select { |*_| deep(n + 1) }
begin
  deep(0)
rescue SystemStackError => e
  puts e.class
end
show { own.map { |*a| a } }
