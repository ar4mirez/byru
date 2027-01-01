# A Range of Integers is counted rather than walked by `succ`: what each of
# its methods answers, and what a program can see of the walk.
def t(name)
  result = begin
    yield
  rescue Exception => e
    "#{e.class}: #{e.message.lines.first&.chomp}"
  end
  puts "#{name}: #{result.inspect}"
end

def seen(range, most = 6, by = :each)
  out = []
  answer = range.__send__(by) { |x| out << x; break :broke if out.size == most }
  [out, answer.equal?(range) ? :self : answer]
end

BIG = 2**62
ENDS = [
  1..3, 1...3, 1..1, 1...1, 1..0, 3..1, -2..2, -2...0, 0..0, 1.., 1..., ..3, ...3, nil..nil,
  BIG - 3..BIG + 1, BIG - 3...BIG + 1, BIG - 1...BIG, BIG..BIG, BIG...BIG, BIG..BIG + 2, BIG - 2.., BIG..,
  -BIG - 3..-BIG + 1, -BIG - 2...-BIG, -BIG..-BIG, -BIG - 5..-BIG - 3, -BIG - 2.., BIG..1, 1..-BIG, BIG..-BIG,
  2**64 - 1..2**64 + 1, 2**64 + 1..2**64 - 1, -2**64 - 1..-2**64 + 1, -2**64..2**64, 2**64 - 1.., ..BIG, ..-BIG, ..-2**70,
  1..3.5, 1...3.0, 1..3r, 1...7r/2, 1..Float::INFINITY, 1..-Float::INFINITY, 1.0..3, 1r..3, 1.5.., nil..3.5,
  "a".."e", "a"..., "8".."11", "a".."", :a..:e, :a.., "a"..."e"
]
ENDS.each do |r|
  t("#{r} each") { seen(r) }
  t("#{r} reverse_each") { r.end.is_a?(Float) && r.end.infinite? ? :endless : seen(r, 6, :reverse_each) }
  t("#{r} each size") { r.each.size }
  t("#{r} reverse size") { r.reverse_each.size }
  t("#{r} first") { r.first(3) }
  t("#{r} lazy") { r.lazy.map { |x| x }.first(2) }
  t("#{r} next") { e = r.each; [e.next, e.peek, e.next] }
  t("#{r} cover") { [0, 1, 2, 3, 2.5, 3r, BIG, -BIG, nil, "c", :c].map { |v| r.cover?(v) } }
  t("#{r} ===") { [0, 1, 2, 3, 2.5, 3r, BIG, -BIG, nil, "c", :c].map { |v| r === v } }
  [1, 3, 2.5, BIG, -2**64, nil, "c", :c].each { |v| t("#{r} include? #{v.inspect}") { r.include?(v) } unless v == :c && r == (:a..) }
  size = begin
    r.size
  rescue TypeError
    next
  end
  next if r.begin.nil? || r.end.nil? || (size && size > 100)
  t("#{r} all") { [r.to_a, r.entries, [*r], r.count, r.to_set.size, r.map { |x| x }, r.minmax] }
  # CRuby overflows taking one from the smallest small Integer: its sum of
  # this one Range is not that of its elements.
  unless r == (-BIG - 2...-BIG)
    t("#{r} sum") { r.sum }
    t("#{r} sum 10") { r.sum(10) }
  end
  t("#{r} sum 0.5") { r.sum(0.5) }
  t("#{r} sum block") { r.sum { |x| x.is_a?(Numeric) ? x * 2 : 1 } }
  t("#{r} inject") { [r.inject(:+), r.inject { |a, b| b }, r.inject(5) { |a, b| a }] }
  t("#{r} slices") { [r.each_slice(2).to_a, r.each_cons(2).to_a, r.each_with_index.to_a, r.find { |x| x == 2 }, r.select { |x| x == 2 }] }
end
t("sum closed") { [(0..10**30).sum, (1..BIG).sum, (-BIG..BIG).sum, (1...2**70).sum(-1), (5..1).sum(3)] }

# What ends the walk, and what it answers.
t("break") { (1..9).each { |x| break x * 2 if x == 4 } }
t("break none") { (1..9).each { break } }
t("next") { a = []; (1..5).each { |x| next if x.odd?; a << x }; a }
t("redo") { n = 0; a = []; (1..3).each { |x| a << x; n += 1; redo if n == 2 }; a }
t("throw") { catch(:out) { (1..).each { |x| throw :out, x if x == 7 } } }
t("raise") { (1..3).each { |x| raise ArgumentError, "at #{x}" if x == 2 } }
t("retry") { n = 0; a = []; begin; (1..3).each { |x| a << x; n += 1; raise "again" if n == 2 }; rescue; retry; end; a }
t("return") { def early = (1..).each { |x| return x if x > 3 }; early }
t("ensure") { a = []; (1..3).each { |x| begin; next if x == 2; a << x; ensure; a << -x; end }; a }
t("for") { a = []; for x in 1..4 do next if x == 2; a << x; end; [a, x] }
t("for empty") { for q in 1..0 do end; q }
t("for break") { for x in 1.. do break x if x == 3 end }
t("closures") { a = []; (1..3).each { |x| a << -> { x += 10 } }; a.map(&:call) }
t("reassigned") { a = []; (1..3).each { |x| a << x; x += 5 }; a }
t("lambda") { a = []; (1..2).each(&->(x) { a << x }); (1..2).reverse_each(&->(x) { a << x }); a }
t("lambda two") { (1..2).each(&->(x, y) { x }) }
t("symbol") { (1..3).each(&:succ) }
t("method") { a = []; (1..3).each(&a.method(:push)); a }
t("params") { a = []; (1..2).each { |x, y| a << [x, y] }; (1..2).each { |*x| a << x }; (1..2).each { a << _1 }; (1..2).each { a << it }; a }
t("arguments") { (1..2).each(1) { } }
t("arguments back") { (1..2).reverse_each(1) { } }
t("arguments to_a") { (1..2).to_a(1) }
t("signatures") { %i[each reverse_each to_a include? count sum].map { |m| [m, Range.instance_method(m).owner, Range.instance_method(m).arity] } }
t("nested") { (1..3).flat_map { |x| (x..3).map { |y| x * y } } }

# Who is asked, and who is not.
class Meets
  attr_reader :v
  def initialize(v) = @v = v
  def coerce(other) = [other, @v]
  def <=>(other) = (puts "  #{@v} <=> #{other}"; @v <=> other)
end
t("to an object that coerces") { Range.new(1, Meets.new(3)).to_a }
t("covers an object that coerces") { (1..3).cover?(Meets.new(2)) }
t("includes an object that coerces") { (1..3).include?(Meets.new(5)) }

class Step
  include Comparable
  attr_reader :v
  def initialize(v) = @v = v
  def succ = (puts "  succ #{@v}"; Step.new(@v + 1))
  def <=>(other) = (puts "  #{@v} <=> #{other.v}"; @v <=> other.v)
  def inspect = "s#{@v}"
  def ==(other) = other.is_a?(Step) && v == other.v
end
a, b = Step.new(1), Step.new(3)
t("own each") { (a..b).each { |x| p x }.equal?(nil) }
t("own each excl") { (a...b).to_a }
t("own sum") { (a..b).sum(0) { |x| x.v } }
t("own cover") { [(a..b).cover?(Step.new(2)), (a...b) === b, (a..b).include?(Step.new(3))] }
t("own reverse") { x = []; (a..b).reverse_each { |s| x << s }; x }

# `<=>` may answer what is not an Integer: it is asked `>` and then `<`.
class Answer
  def initialize(v) = @v = v
  def >(other) = (puts "  #{@v} > #{other}"; @v > other)
  def <(other) = (puts "  #{@v} < #{other}"; @v < other)
end
class Odd
  attr_reader :v
  def initialize(v) = @v = v
  def <=>(other) = Answer.new(@v <=> other.v)
  def succ = Odd.new(@v + 1)
end
o = Range.new(Odd.new(1), Odd.new(3))
t("odd cover") { [o.cover?(Odd.new(0)), o.cover?(Odd.new(1)), o.cover?(Odd.new(2)), o === Odd.new(4)] }
t("odd each") { o.map(&:v) }
class Never
  def succ = self
  def <=>(other) = equal?(other) ? 0 : nil
end
t("incomparable") { n = Never.new; r = (n..n); [r.cover?(Never.new), r.cover?(n), r.to_a.size] }

# Ranges of other kinds.
t("subclass") { class Sub < Range; end; s = Sub.new(1, 3); [s.to_a, s.sum, s.each { }.class, s.frozen?, seen(s), s.include?(2)] }
t("subclass each") { class Own < Range; def each; yield 100; yield 200; end; end; s = Own.new(1, 3); [s.to_a, s.sum, s.sum { |x| x }, s.map { |x| x }, s.count, s.include?(100), s.inject(:+), s.first(2)] }
t("singleton each") { s = Sub.new(1, 3); def s.each = yield(7); [s.to_a, s.sum, s.entries] }
t("subclass size") { class Sized < Range; def size = 99; end; s = Sized.new(1, 3); [s.count, s.size, s.count(2), s.count(&:odd?), s.to_a] }
t("count big") { [(1..BIG).count, (-BIG...BIG).count, (BIG..1).count, (1..).count, (..1).count] }
t("dup") { d = (1..3).dup; [d.to_a, d.frozen?, (1..3).clone.to_a] }
t("allocated") { Range.allocate.each { } }
t("allocated sum") { Range.allocate.sum }
t("allocated back") { Range.allocate.reverse_each { } }
t("ivars") { (1..3).instance_variables }
t("time") { (Time.at(0)..Time.at(3)).each { } }
t("time cover") { (Time.at(0)..Time.at(3)).include?(Time.at(2)) }
require "date"
t("date") { (Date.new(2024, 2, 28)..Date.new(2024, 3, 1)).map(&:to_s) }
t("date cover") { (Date.new(2024, 2, 28)..Date.new(2024, 3, 1)).cover?(Date.new(2024, 2, 29)) }

# Enumerators over a Range, fibers, threads.
t("enumerator") { e = (1..3).each; [e.next, e.next, e.next, (e.next rescue $!.class), e.size, e.inspect, e.with_index(1).to_a] }
t("endless enumerator") { e = (BIG - 1..).each; [e.next, e.next, e.next] }
t("lazy") { (1..).lazy.select(&:even?).map { |x| x * x }.first(3) }
t("zip") { (1..3).zip(4..6, 7..) }
t("fiber") { f = Fiber.new { (1..3).each { |x| Fiber.yield x }; :done }; 5.times.map { f.alive? ? f.resume : :dead } }
t("threads") { n = 0; l = 4.times.map { |k| Thread.new { s = 0; (1..20_000).each { |x| s += x; Thread.pass if x % 5000 == 0 }; s } }; l.map(&:value).uniq }
t("killed") { h = Thread.new { (1..).each { } }; sleep 0.01; h.kill; h.join.class }
require "timeout"
t("timeout") { Timeout.timeout(0.05) { (1..).each { } } }

# Where the block was called from.
def where = (1..1).each { |x| return caller(0).map { |l| l[/\d+:in .*/] }.first(4) }
t("caller") { where }
t("backtrace") { begin; (1..2).each { raise "x" }; rescue => e; e.backtrace.map { |l| l[/\d+:in .*/] }.first(3); end }
t("backtrace back") { begin; (1..2).reverse_each { raise "x" }; rescue => e; e.backtrace.map { |l| l[/\d+:in .*/] }.first(3); end }
t("deep") { def deep(n) = (1..1).each { deep(n + 1) }; deep(0) }
t("tracepoint") { a = []; tp = TracePoint.new(:line, :call, :return) { |x| a << [x.event, x.lineno - __LINE__, x.method_id] }; tp.enable { (1..2).each { |x|
  x
} }; a }
