# What a block that takes one Array apart over its parameters binds, by every
# way into a block, and what a program can see of it.

def show(label)
  value = begin
    yield
  rescue Exception => e
    "#{e.class}: #{e.message.lines.first.chomp}"
  end
  puts "#{label}: #{value.inspect}"
end

def one(object) = yield(object)
def two(a, b) = yield(a, b)
def three(a, b, c) = yield(a, b, c)
def none = yield
def splat(*all) = yield(*all)
# Warm, so that the site has settled how it binds, and cold.
def warm(object, &block) = [object, object, object].map { |each| one(each, &block) }.last

class Sub < Array; end
class Odd < Array
  def to_a = [:to_a]
  def to_ary = [:to_ary]
  def [](*) = :aref
  def each = yield(:each)
  def size = 1
  def length = 1
  def first(*) = :first
end
alone = [1, 2, 3]
def alone.to_ary = [:own]
shifted = (0..6).to_a
3.times { shifted.shift }
unshifted = [3, 4]
unshifted.unshift(2)
unshifted.unshift(1)

GIVEN = {
  "[]" => [], "[nil]" => [nil], "[1]" => [1], "[1, 2]" => [1, 2], "[1, 2, 3]" => [1, 2, 3],
  "five" => [1, 2, 3, 4, 5], "nested" => [1, [2, 3]], "nested first" => [[1, 2], 3],
  "one nested" => [[1, 2]], "hash last" => [1, {a: 1}], "hash alone" => [{a: 1}],
  "frozen" => [1, 2].freeze, "shared" => [0, 1, 2, 3, 4, 5, 6, 7].drop(2), "shifted" => shifted,
  "unshifted" => unshifted, "subclass" => Sub[1, 2], "odd" => Odd[1, 2, 3], "singleton" => alone,
  "nil" => nil, "false" => false, "5" => 5, "string" => "ab", "hash" => {a: 1}, "range" => (1..2),
  "symbol" => :s, "false inside" => [false, nil, 3]
}

BLOCKS = {
  "|a|" => proc { |a| a },
  "|a,|" => proc { |a,| a },
  "|a, b|" => proc { |a, b| [a, b] },
  "|a, b, c|" => proc { |a, b, c| [a, b, c] },
  "|a, b,|" => proc { |a, b,| [a, b] },
  "|a, b; c|" => proc { |a, b; c| [a, b, c] },
  "|a, (b, c)|" => proc { |a, (b, c)| [a, b, c] },
  "|(a, b), c|" => proc { |(a, b), c| [a, b, c] },
  "|(a, b), (c, d), e|" => proc { |(a, b), (c, d), e| [a, b, c, d, e] },
  "|(a, (b, c)), d = 7|" => proc { |(a, (b, c)), d = 7| [a, b, c, d] },
  "|(a, b), c, *d|" => proc { |(a, b), c, *d| [a, b, c, d] },
  "|(a, *b), c|" => proc { |(a, *b), c| [a, b, c] },
  "|(a, b)|" => proc { |(a, b)| [a, b] },
  "|(a, b),|" => proc { |(a, b),| [a, b] },
  "|a, b = 8|" => proc { |a, b = 8| [a, b] },
  "|a, b = a|" => proc { |a, b = a| [a, b] },
  "|a = 8|" => proc { |a = 8| a },
  "|a = 8, b = 9|" => proc { |a = 8, b = 9| [a, b] },
  "|a = 8, b = a, *c|" => proc { |a = 8, b = a, *c| [a, b, c] },
  "|a, *b|" => proc { |a, *b| [a, b] },
  "|a, *|" => proc { |a, *| a },
  "|*a|" => proc { |*a| a },
  "|*a, b|" => proc { |*a, b| [a, b] },
  "|a, *b, c|" => proc { |a, *b, c| [a, b, c] },
  "|a = 8, b|" => proc { |a = 8, b| [a, b] },
  "|a, b = 8, *c, d|" => proc { |a, b = 8, *c, d| [a, b, c, d] },
  "|a, k: 9|" => proc { |a, k: 9| [a, k] },
  "|a, b, k: 9|" => proc { |a, b, k: 9| [a, b, k] },
  "|a, b, **k|" => proc { |a, b, **k| [a, b, k] },
  "|a, b, **nil|" => proc { |a, b, **nil| [a, b] },
  "|a, b, &c|" => proc { |a, b, &c| [a, b, c] },
  "|_, _|" => proc { |_, _| _ },
  "|_, b, _|" => proc { |_, b, _| [_, b] },
  "|_a, (_a, b)|" => proc { |_a, (_a, b)| [_a, b] },
  "_1" => proc { _1 },
  "_1, _2" => proc { [_1, _2] },
  "_3" => proc { _3 },
  "it" => proc { it },
  "none" => proc { :none },
  "lambda |a, b|" => lambda { |a, b| [a, b] },
  "lambda |a,|" => lambda { |a,| a },
  "lambda |a|" => lambda { |a| a },
  "lambda |a, b = 8|" => lambda { |a, b = 8| [a, b] },
  "lambda |a, *b|" => lambda { |a, *b| [a, b] },
  "lambda |(a, b), c|" => lambda { |(a, b), c| [a, b, c] },
  "lambda none" => lambda { :none },
}
def two_required(a, b) = [a, b]
BLOCKS["method"] = method(:two_required).to_proc

BLOCKS.each do |name, block|
  puts "== #{name} #{block.arity} #{block.parameters}"
  GIVEN.each do |label, value|
    answers = {
      "yield" => -> { one(value, &block) }, "warm" => -> { warm(value, &block) },
      "call" => -> { block.call(value) }, "()" => -> { block.(value) }, "[]" => -> { block[value] },
      "yield()" => -> { block.yield(value) }, "===" => -> { block === value },
      "splat" => -> { splat(value, &block) }, "splatted" => -> { block.call(*[value]) },
      "each" => -> { out = nil; [value].each { |v| out = v }; [value].map(&block).first },
    }.transform_values { |way| begin; way.call; rescue ArgumentError => e; e.message; end }
    groups = answers.group_by { |_, v| v.inspect }.map { |v, ways| "#{v}#{" by #{ways.map(&:first).join(" ")}" if ways.size != answers.size}" }
    puts "#{label}: #{groups.join(" | ")}"
  end
  show("none") { none(&block) }
  show("none call") { block.call }
  show("two") { two([1, 2], 3, &block) }
  show("two call") { block.call([1, 2], 3) }
  show("three") { three(1, [2, 3], 4, &block) }
  show("three call") { block.call(1, [2, 3], 4) }
  show("four call") { block.call(1, [2, 3], 4, 5) }
  show("keywords") { block.call([1, 2], k: 1) }
end

puts "== nothing of the Array is asked"
class Loud < Array
  %i[to_ary to_a [] each size length first last at slice dig fetch].each do |name|
    define_method(name) { |*a, &b| puts "asked #{name}"; super(*a, &b) }
  end
  def respond_to?(*a) = (puts("asked respond_to?"); super)
end
show("loud") { one(Loud.new([1, 2])) { |a, b| [a, b] } }
show("loud splat") { one(Loud.new([1, 2])) { |a, *b| [a, b] } }
show("loud call") { proc { |a, b| [a, b] }.call(Loud.new([1, 2])) }

puts "== the values are taken once"
pair = [1, 2]
show("cleared") { one(pair) { |a, b| pair.clear; GC.start; [a, b, pair] } }
pairs = [[1, 2], [3, 4], [5, 6]]
seen = []
pairs.each { |a, b| seen << [a, b]; pairs.last[1] = 9; pairs.shift if a == 1 }
p seen, pairs
changed = ["a".dup, "b".dup]
one(changed) { |a, b| a << "x"; changed[1] = 0; p [a, b, changed] }
one(changed) { |a, *b| b << 1; p changed, b }

puts "== assignment, closures, binding"
held = []
[[1, 2], [3, 4]].each { |a, b| held << -> { a += 1; [a, b] } }
p held.map(&:call), held.map(&:call)
[[1, 2]].each { |a, b| c = binding; c.local_variable_set(:a, 7); p a, c.local_variables.first(2), c.local_variable_get(:b) }
[[1, 2]].each { |a, b| p eval("a + b") }
x = 10
[[1, 2]].each { |a, b; x| x = a; p x }
p x
[[1, [2, 3]]].each { |a, (b, c)| p binding.local_variables.first(3) }

puts "== control"
p([[1, 2], [3, 4]].each { |a, b| break [b, a] if a == 3 })
p([[1, 2], [3, 4]].map { |a, b| next a if a == 1; b })
tries = 0
p([[1, 2]].map { |a, b| tries += 1; a += 10; redo if tries < 3; [a, b] })
def leaves = [[1, 2], [3, 4]].each { |a, b| return [a, b] if b == 4 }
p leaves
p(catch(:out) { [[1, 2]].each { |a, b| throw :out, [b, a] } })
def retries
  n = 0
  begin
    [[1, 2]].each { |a, b| n += 1; raise "again" if n < 3; return [a, b, n] }
  rescue
    retry
  end
end
p retries
def ensures = [[1, 2]].each { |a, b| begin; return a; ensure; puts "ensure #{b}"; end }
p ensures
show("raised") { one([1, 2]) { |a, b| raise "#{a} #{b}" } }
p(one([1, 2]) { |a, b| begin; raise "x"; rescue; [a, b, $!.message]; end })
lam = ->(a, b = 2) { return [a, b]; :never }
p lam.call(1), lam.(1, 3), lam[4], [lam.call([5])].first
p [[1, 2]].each(&->((a, b)) { return_value = a }) rescue p $!.class
def through_lambda = [->(a) { return a }.call(1), ->(a, *b) { return b }.call(1, 2, 3), 9]
p through_lambda
p ->(a) { break a; 1 }.call(5)
orphan = proc { |a, b| return a }
def runs(block) = block.call([1, 2])
show("orphan") { Thread.new { begin; runs(orphan); rescue LocalJumpError => e; e.reason; end }.value }

puts "== self, super and yield inside"
class Base; def go(a, b) = [:base, a, b]; end
class Derived < Base
  def go(a, b) = [[a, b]].map { |c, d| super(d, c) }
  def zsuper(a, b) = [[3, 4]].map { |c, d| [c, d, yield(c, d), self.class, block_given?, __method__] }
end
p Derived.new.go(1, 2)
p Derived.new.zsuper(1, 2) { |a, b| [b, a] }
class Base
  define_method(:defined) { |a, b| [a, b] }
  define_method(:rest) { |a, *b| [a, b] }
  define_method(:held, &proc { |a, b| [self.class, a, b] })
end
show("define_method one") { Base.new.defined([1, 2]) }
show("define_method") { Base.new.defined(1, 2) }
show("define_method rest") { Base.new.rest([1, 2]) }
show("define_method proc") { Base.new.held([1, 2]) }
show("instance_exec") { "s".instance_exec([1, 2]) { |a, b| [self, a, b] } }
show("instance_exec two") { "s".instance_exec([1, 2], 3) { |a, b| [self, a, b] } }
show("instance_eval") { [1, 2].instance_eval { |a, b| [self, a, b] } }
show("class_exec") { String.class_exec([1, 2]) { |a, b| [self, a, b] } }
show("class_exec rest") { String.class_exec([1, 2]) { |a, *b| [self, a, b] } }
show("tap, then") { [[1, 2].then { |a, b| [b, a] }, [1, 2].tap { |a, b| p [a, b] }] }

puts "== Proc"
add = proc { |a, b, c| [a, b, c] }
p add.curry[1][2][3], add.curry(2)[1][2], (add >> ->(r) { r.size }).call([1, 2]), (add << ->(r) { [r, r] }).call(1)
p add.lambda?, add.dup.call([1, 2]), add.clone[[1, 2]]
flagged = proc { |a, *b| [a, b] }
p flagged.ruby2_keywords.call(1, k: 2)
p flagged.call([1, {k: 2}])
class Own < Proc; def call(*a) = [:own, super]; end
own = Own.new { |a, b| [a, b] }
p own.call([1, 2]), own.([1, 2]), own[[1, 2]], own === [1, 2], own.yield([1, 2]), one([1, 2], &own)
p proc { |a, b| [a, b] }.method(:call).call([1, 2]), proc { |a, b| [a, b] }.public_send(:call, [1, 2])
case [1, 2] when proc { |a, b| a + b == 3 } then puts "matched" end
p [[1, 2], [3, 4]].to_h { |a, b| [b, a] }

puts "== what each method hands over"
hash = {a: 1, b: 2}
p hash.each { |k, v| p [k, v] }, hash.each_pair { |k, v| p [k, v] }.size, hash.each { |kv| p kv }.size
p hash.map { |k, v| [v, k] }, hash.map { |kv| kv }, hash.map { |k,| k }, hash.map { |k, *v| v }, hash.map { _1 }, hash.map { [_2, _1] }, hash.map { it }
p hash.any? { |k, v| v == 2 }, hash.all? { |k, v| v }, hash.count { |k, v| v > 1 }, hash.find { |k, v| v == 2 }, hash.sum { |k, v| v }
p hash.each_with_index.map { |(k, v), i| [k, v, i] }, hash.each_with_index.map { |kv, i| [kv, i] }, hash.each_with_index.to_a
p hash.each_with_object([]) { |(k, v), memo| memo << v << k }, hash.inject(0) { |s, (k, v)| s + v }, hash.reduce { |a, b| a + b }
p hash.min_by { |k, v| -v }, hash.sort_by { |k, v| -v }, hash.group_by { |k, v| v.odd? }, hash.partition { |k, v| v > 1 }, hash.flat_map { |k, v| [k] * v }
p hash.select { |k, v| v > 1 }, hash.reject { |k, v| v > 1 }, hash.filter_map { |k, v| k if v > 1 }, hash.each_slice(1).map { |a, b| [a, b] }, hash.each_cons(2).map { |a, b| [a, b] }, hash.zip([1, 2]).map { |(k, v), n| [k, v, n] }
p hash.each_entry.map { |k, v| [k, v] }, hash.to_h { |k, v| [v, k] }, hash.delete_if { |k, v| v == 2 }
p [[1, 2], [3, 4]].each_with_index.map { |(a, b), i| a + b + i }, [[1, [2, 3]]].each_with_index.map { |(a, (b, c)), i| [a, b, c, i] }
p [[1, 2], [3, 4]].inject { |(a, b), (c, d)| [a + c, b + d] }, [[2, 1], [1, 2]].sort { |(a, b), (c, d)| a <=> c }, [[2, 1], [1, 2]].max_by { |a, b| b }
p [[1, 2], [3, 4]].each_slice(2).map { |a, b| [b, a] }, %w[a b].each_with_index.to_h { |s, i| [s, i] }, [[1, 2]].cycle.first(2), [3, 4].each_with_index.select { |a, i| i > 0 }
made = Enumerator.new { |y| y.yield(1, 2); y.yield([3, 4]); (y << [5, 6]) << 7; y.yield }
p Enumerator.new { |y| p y.yield(1, 2), y.yield([3, 4]), (y << [5, 6]).class, y.yield }.each { |a, b| [b, a] }
p made.each { |a, b| p [a, b]; :answer }, made.each { |a| p a }, made.each { |a, *b| p [a, b] }
p made.map { |a, b| b }, made.each_with_index.map { |(a, b), i| [a, b, i] }, made.next, made.with_object(1).map { |(a, b), c| [a, b, c] }
p (1..3).each_with_index.map { |a, i| a * i }, (1..3).each_slice(2).map { |a, b| [a, b] }, (1..2).zip(3..4).map { |a, b| a * b }
S = Struct.new(:x, :y)
p S.new(1, 2).each_pair.map { |k, v| [k, v] }, S.new(1, 2).each { |a, b| p [a, b] }.to_a, S.new([1, 2], 3).each.map { |a, b| [a, b] }

puts "== where it runs"
def deep(a, b) = [[a, b]].each { |x, y| puts caller(0, 3).map { |l| l[/:\d+:in.*/] } }
deep(1, 2)
proc { |a, b| puts caller(0, 2).map { |l| l[/:\d+:in.*/] } }.call([1, 2])
->(a, *b) { puts caller_locations(0, 1).map { |l| [l.lineno, l.label].inspect } }.call(1)
begin
  {a: 1}.each { |k, v| raise "here" }
rescue => e
  puts e.backtrace.values_at(0, 2).map { |l| l[/:\d+:in.*/] }
end
def endless(pair) = one(pair) { |a, b| endless([b, a]) }
show("too deep") { endless([1, 2]) }
again = proc { |a, b| again.call([b, a]) }
show("too deep call") { again.call([1, 2]) }
rest = proc { |*a| rest.call(*a) }
show("too deep rest") { rest.call(1) }
events = []
trace = TracePoint.new(:call, :return, :line) { |t| events << [t.event, t.lineno, t.method_id] if t.path == __FILE__ }
trace.enable { one([1, 2]) { |a, b| a }; proc { |a, b| b }.call([1, 2]); ->(a) { a }.call(1); one(1) { |*a| a } }
p events
p Thread.new([1, 2]) { |a, b| [a, b] }.value, Thread.new([1, 2], 3) { |a, b| [a, b] }.value
p Fiber.new { |a, b| c, d = Fiber.yield([b, a]); [c, d] }.then { |f| [f.resume([1, 2]), f.resume([3, 4])] }
p Fiber.new { [[1, 2]].each { |a, b| Fiber.yield [a, b] }; :end }.then { |f| [f.resume, f.resume] }
