# What a multiple assignment, a bracketed parameter and a `for` with several
# variables do, as CRuby 4.0.10 does them (#131).
#
# A TypeError's text is ruby/spec's here, 4.1's "into Array", where 4.0.10 says
# "to Array".

$log = []
def log(name, value = name)
  $log << name
  value
end

def show(label)
  $log.clear
  answer = yield
  puts "#{label}: #{answer.inspect}#{" log #{$log.inspect}" unless $log.empty?}"
rescue Exception => e
  puts "#{label}: #{e.class}: #{e.message.lines.first&.chomp&.sub(" to Array", " into Array")}#{" log #{$log.inspect}" unless $log.empty?}"
end

class Sink
  attr_reader :seen
  def initialize(name = :s) = (@name = name; @seen = [])
  def a=(v)
    log([@name, :a, v]); @seen << v
  end
  def b=(v)
    log([@name, :b, v]); @seen << v
  end
  def []=(*k, v)
    log([@name, k, v])
    @seen << v
  end
end

puts "-- how many"
two = [1, 2]
many = [1, 2, 3, 4, 5]
show("exact") { a, b = two; [a, b] }
show("few") { a, b, c = two; [a, b, c] }
show("many") { a, b = many; [a, b] }
show("empty") { a, b = []; [a, b] }
show("empty variable") { e = []; a, b = e; [a, b] }
show("ten") { x = (1..10).to_a; a, b, c, d, e, f, g, h, i, j = x; [a, b, c, d, e, f, g, h, i, j] }
show("trailing comma") { a, = many; a }
show("trailing comma, none") { a, = []; a }
show("splat last") { a, *b = many; [a, b] }
show("splat first") { *a, b = many; [a, b] }
show("splat middle") { a, *b, c = many; [a, b, c] }
show("splat only") { *a = many; [a, a.equal?(many)] }
show("splat of one") { *a = 5; a }
show("splat of nil") { *a = nil; a }
show("splat short") { *a, b, c = [1]; [a, b, c] }
show("splat short both sides") { a, b, *c, d, e = [1, 2, 3]; [a, b, c, d, e] }
show("splat short, two after") { a, *b, c, d = [1, 2]; [a, b, c, d] }
show("splat none after") { a, b, *c = [1]; [a, b, c] }
show("bare splat") { a, * = many; a }
show("bare splat first") { *, a = many; a }
show("bare splat middle") { a, *, b = many; [a, b] }
show("bare splat alone") { * = many }
show("bare splat short") { a, *, b, c = [1, 2]; [a, b, c] }
show("nil") { a, b = nil; [a, b] }
show("integer") { a, b = 5; [a, b] }
show("string") { a, b = "xy"; [a, b] }
show("hash") { a, b = { a: 1, b: 2 }; [a, b] }
show("range") { a, b = 1..2; [a, b] }
show("splat of a range") { a, b = *1..2; [a, b] }
show("splat of a hash") { a, b = *{ a: 1, b: 2 }; [a, b] }
show("literal with splat") { a, b, c = 0, *two; [a, b, c] }
show("literal, more values") { a, b = log(1), log(2), log(3); [a, b] }
show("literal, fewer values") { a, b, c = log(1), log(2); [a, b, c] }

puts "-- nested"
show("nested") { a, (b, c), d = [1, [2, 3], 4]; [a, b, c, d] }
show("nested few") { a, (b, c), d = [1, [2]]; [a, b, c, d] }
show("nested no array") { a, (b, c), d = 1, 2, 3; [a, b, c, d] }
show("nested splats") { a, (b, *c), *d = [1, [2, 3, 4], 5, 6]; [a, b, c, d] }
show("nested splat middle") { (a, *b, c), *d, (e, f) = [[1, 2, 3, 4], 5, 6, [7, 8]]; [a, b, c, d, e, f] }
show("nested deep") { a, (b, (c, (d, *e))), f = 1, [2, [3, [4, 5, 6]]], 7; [a, b, c, d, e, f] }
show("nested alone") { (a, b) = two; [a, b] }
show("nested twice") { ((a, b)) = [[1, 2]]; [a, b] }

puts "-- the value of the expression"
show("array") { (a, b = many).equal?(many) }
show("literal") { (a, b = 1, 2) }
show("integer") { (a, b = 5) }
show("nil") { (a, b = nil) }
show("chained") { y = 2; x = (a, b = y, z = 3, 4); [x, a, b, y, z] }
show("splat") { (a, *b = many).equal?(many) }
show("last in a method") { def last_one = (@q, @r = [7, 8]); last_one }
show("as an argument") { [(a, b = 1, 2), a, b] }
show("in a condition") { n = nil; (a, b = n) ? :yes : :no }
show("in a condition, array") { (a, b = many) ? :yes : :no }

puts "-- order"
show("receivers, indexes, value, writes") do
  r = Sink.new(:r)
  s = Sink.new(:s)
  log(:r1, r)[log(:i1)], log(:s1, s).a, log(:r2, r)[log(:i2), log(:i3)] = log(:v, [1, 2, 3])
end
show("nested order") do
  r = Sink.new(:r)
  log(:x, r)[0], (log(:y, r).a, log(:z, r)[1]), log(:w, r).b = log(:v, [1, [2, 3], 4])
end
show("splat order") do
  r = Sink.new(:r)
  log(:x, r)[0], *log(:y, r).a, log(:z, r).b = log(:v, [1, 2, 3, 4])
end
show("literal order") do
  r = Sink.new(:r)
  log(:x, r)[log(:i)], log(:y, r).a = log(:v1), log(:v2)
end
show("index splat") { r = Sink.new; k = [1, 2]; r[*k], r[0, *k] = 5, 6 }
show("safe navigation") { r = nil; begin; eval("r&.a, b = 1, 2; b"); rescue SyntaxError; :syntax; end }

puts "-- kinds of target"
module Names; end
show("constants") { ONE, TWO = [1, 2]; [ONE, TWO] }
show("scoped constants") { Names::A, Names::B = [3, 4]; [Names::A, Names::B] }
show("scoped constants order") { log(:m, Names)::C, log(:n, Names)::D = log(:v, [5, 6]); [Names::C, Names::D] }
show("top constants") { ::TOP_A, ::TOP_B = 7, 8; [TOP_A, TOP_B] }
show("scoped constant in a group") { a, (Names::E, b), Names::F = [1, [2, 3], 4]; [a, b, Names::E, Names::F] }
show("scoped constant with a splat") { a, *Names::G, b = [1, 2, 3, 4]; [a, b, Names::G] }
show("scoped constant, no module") { x = 5; x::H, b = 1, 2 }
show("globals") { $ga, $gb = [1, 2]; [$ga, $gb] }
show("instance variables") { @a, @b = [1, 2]; [@a, @b] }
class HasClassVariables
  def go = (@@a, *@@b = [1, 2, 3]; [@@a, @@b])
end
show("class variables") { HasClassVariables.new.go }
show("mixed") { x = [0, 0]; a, @m, $m, x[1], *b = [1, 2, 3, 4, 5, 6]; [a, @m, $m, x, b] }
show("last match") { $~, a = [nil, 1]; [$~, a] }
show("last match refused") { a, $~ = [1, 2] }
show("frozen receiver") { o = Object.new; def o.inspect = "frozen one"; o.freeze; o.instance_eval { a, @b, @c = [1, 2, 3] } }
show("private setter") { class Priv; def go = (self.v, b = [1, 2]; [@v, b]); private def v=(x); @v = x; end; end; Priv.new.go }
show("missing setter") { o = Object.new; a, o.nope, b = [1, 2, 3] }

puts "-- one variable twice, and its own source"
show("same local") { a, a = [1, 2]; a }
show("same local, literal") { a, a = 1, 2; a }
show("underscore") { _, _, a = [1, 2, 3]; [_, a] }
show("same in a group") { a, (a, b), a = [1, [2, 3], 4]; [a, b] }
show("swap") { a, b = 1, 2; a, b = b, a; [a, b] }
show("rotate") { a = [1, 2, 3]; a[0], a[1], a[2] = a[1], a[2], a[0]; a }
show("source is a target") { a = [1, 2]; a, a[0] = a; a }
show("source is a target, second") { a = [1, 2]; b, a = a; [a, b] }
show("source is an index target") { a = [1, 2, 3]; a[2], a[1], a[0] = a; a }
show("source is an index target with a splat") { a = [1, 2, 3]; a[0], *a[1] = a; a }
show("nested source") { a = [1, [2, 3]]; a[1], (b, c) = a; [a, b, c] }

puts "-- an Array its own setter changes"
class Eats
  def initialize(from) = @from = from
  def x=(v)
    log([:x, v]); @from.clear
  end
  def y=(v)
    log([:y, v]); @from.push(:late)
  end
end
show("cleared") { s = [1, 2, 3]; e = Eats.new(s); e.x, a, b = s; [a, b, s] }
show("cleared, splat") { s = [1, 2, 3]; e = Eats.new(s); e.x, *a = s; [a, s] }
show("grown") { s = [1]; e = Eats.new(s); e.y, a, b = s; [a, b, s] }
show("inner cleared before it is reached") { i = [2, 3]; s = [1, i]; e = Eats.new(i); e.x, (a, b) = s; [a, b, s] }
show("index writes the source") { s = [1, 2, 3]; s[1], a, b = s; [a, b, s] }

puts "-- to_ary"
class Answers
  def initialize(answer) = @answer = answer
  def to_ary = (log(:to_ary); @answer)
end
show("array") { a, b = Answers.new([1, 2]); [a, b] }
show("array, value") { o = Answers.new([1, 2]); (a, b = o).equal?(o) }
show("nil") { o = Answers.new(nil); a, b = o; [a.equal?(o), b] }
show("wrong") { a, b = Answers.new(5) }
show("false") { a, b = Answers.new(false) }
show("subclass") { a, b = Answers.new(Class.new(Array).new([1, 2])); [a, b] }
show("splat") { a, *b = Answers.new([1, 2, 3]); [a, b] }
show("splat only") { *a = Answers.new([1, 2, 3]); a }
show("nested") { a, (b, c) = 1, Answers.new([2, 3]); [a, b, c] }
show("nested after a write") { r = Sink.new; r.a, (b, c), r.b = 1, Answers.new([2, 3]), 4; [b, c] }
show("raises") { o = Object.new; def o.to_ary = raise("no"); a, b = o }
show("raises, rescued around the value") do
  o = Object.new
  def o.to_ary = raise("late")
  a, b = begin; o; rescue; :rescued; end
end
show("raises, rescued around the statement") do
  o = Object.new
  def o.to_ary = raise("late")
  begin; a, b = o; rescue => e; e.message; end
end
show("raises, after an ensure") do
  o = Object.new
  def o.to_ary = raise("late")
  a, b = begin; o; ensure; log(:ensure); end
end
show("private") { o = Object.new; class << o; private def to_ary = [1, 2]; end; a, b = o; [a, b] }
show("method_missing") { o = Object.new; def o.method_missing(n, *) = n == :to_ary ? [log(n), 2] : super; a, b = o; [a, b] }
show("method_missing, respond_to_missing? false") do
  o = Object.new
  def o.respond_to_missing?(n, all) = (log([n, all]); false)
  def o.method_missing(n, *) = n == :to_ary ? [log(n), 2] : super
  a, b = o
  [a.equal?(o), b]
end
show("to_a is not asked") { o = Object.new; def o.to_a = [1, 2]; a, b = o; [a.equal?(o), b] }
show("throws") { o = Object.new; def o.to_ary = throw(:out, :thrown); catch(:out) { a, b = o; :not } }
show("BasicObject") { a, b = BasicObject.new; [BasicObject === a, b] }
show("the class of a class") { a, b = String; [a, b] }
show("a class with to_ary") { c = Class.new { def self.to_ary = [1, 2] }; a, b = c; [a, b] }
show("fiber") { o = Object.new; def o.to_ary = [Fiber.yield(1), 2]; f = Fiber.new { a, b = o; [a, b] }; [f.resume, f.resume(9)] }
show("added later") do
  k = Class.new
  o = k.new
  answers = 2.times.map { |i| a, b = o; k.define_method(:to_ary) { [i, :now] }; [a.equal?(o), b] }
  a, b = o
  [answers, a, b]
end

puts "-- subclasses and redefined methods"
class Odd < Array
  def [](*) = log(:[], :wrong)
  def size = log(:size, 0)
  def length = log(:length, 0)
  def each = log(:each, self)
  def to_ary = log(:to_ary, [:wrong])
  def to_a = log(:to_a, [:wrong])
end
show("subclass") { a, b = Odd.new([1, 2]); [a, b] }
show("subclass splat") { a, *b, c = Odd.new([1, 2, 3, 4]); [a, b, b.class, c] }
show("subclass splat only") { *a = Odd.new([1, 2]); [a, a.class] }
show("subclass nested") { a, (b, *c) = 1, Odd.new([2, 3, 4]); [a, b, c, c.class] }
show("singleton") { x = [1, 2]; def x.[](*) = :wrong; a, b = x; [a, b] }
show("extended") { x = [1, 2].extend(Module.new { def at(*) = :wrong; def first(*) = :wrong }); a, *b = x; [a, b, b.class] }

puts "-- the splat's Array"
show("new") { s = [1, 2, 3]; *a = s; a << 4; s }
show("new, after one") { s = [1, 2, 3]; a, *b = s; b << 4; b[0] = 9; [s, b] }
show("source changed after") { s = [1, 2, 3]; a, *b = s; s[1] = 9; s.shift; [s, b] }
show("frozen source") { s = [1, 2, 3].freeze; a, *b = s; [a, b, b.frozen?] }
show("shifted source") { s = [0, 0, 1, 2, 3]; s.shift(2); a, *b, c = s; [a, b, c] }
show("shared source") { s = (1..40).to_a; t = s[5..]; a, b, *c = t; [a, b, c.size, c.last] }
show("long") { s = (1..10_000).to_a; a, *b = s; *c, d = s; [a, b.size, b.sum, c.size, d] }
show("constant literal") { r = 2.times.map { a, *b = [1, 2, 3]; b << a; b }; r }

puts "-- parameters"
show("each_with_index") { [[1, 2], [3, 4]].each_with_index.map { |(a, b), i| [a, b, i] } }
show("each_with_object") { { a: 1, b: 2 }.each_with_object([]) { |(k, v), m| m << v << k } }
show("inject") { { a: 1, b: 2 }.inject(0) { |s, (k, v)| s + v } }
show("splat in brackets") { [[[1, 2, 3], 4]].each { |(a, *b), c| break [a, b, c] } }
show("splat first in brackets") { [[[1, 2, 3], 4]].each { |(*a, b), c| break [a, b, c] } }
show("bare splat in brackets") { [[[1, 2, 3], 4]].each { |(a, *), c| break [a, c] } }
show("deep") { [[[1, [2, [3, 4]]], 5]].each { |(a, (b, (c, d))), e| break [a, b, c, d, e] } }
show("too few in brackets") { [[[1], 4]].each { |(a, b), c| break [a, b, c] } }
show("nil in brackets") { [[nil, 4]].each { |(a, b), c| break [a, b, c] } }
show("alone in brackets") { [[1, 2]].each { |(a, b)| break [a, b] } }
show("with everything") do
  p1 = proc { |(a, b), c = 0, *d, (e, *f), k: 0, **o, &blk| [a, b, c, d, e, f, k, o, blk] }
  [p1.call([1, 2], 3, 4, [5, 6]), p1.call([1, 2], [5, 6], k: 7, z: 8), p1.call([[1, 2], [3, 4]])]
end
show("lambda") { l = ->((a, b), c) { [a, b, c] }; [l.call([1, 2], 3), l.call(1, 2)] }
show("lambda arity") { ->((a, b), c) {}.call([1, 2]) }
show("lambda with to_ary") { ->((a, b)) { [a, b] }.call(Answers.new([1, 2])) }
def brackets((a, b), c = 0, *d, (e, f), k: 0) = [a, b, c, d, e, f, k]
show("method") { [brackets([1, 2], [3, 4]), brackets([1, 2], 5, 6, [3, 4], k: 7)] }
show("method, to_ary raising") { o = Object.new; def o.to_ary = raise("param"); brackets(o, 1) }
show("default reads a bracket") { proc { |(a, b), c = (a + b)| c }.call([1, 2]) }
show("block-local") { x = 5; [[[1, 2], 3]].each { |(a, b), c; x| x = a }; x }
show("parameters") { method(:brackets).parameters }

puts "-- for"
show("two") { r = []; for a, b in [[1, 2], [3], 4, nil]; r << [a, b]; end; [r, a, b] }
show("splat") { r = []; for a, *b in [[1, 2, 3], [3]]; r << [a, b]; end; r }
show("nested") { r = []; for c, (a, b) in [[3, [1, 2]]]; r << [a, b, c]; end; r }
show("other targets") { x = [0, 0]; for @f, x[1] in [[1, 2], [3, 4]]; end; [@f, x] }
show("hash") { r = []; for k, v in { a: 1, b: 2 }; r << [k, v]; end; r }
show("to_ary") { r = []; for a, b in [Answers.new([1, 2])]; r << [a, b]; end; r }

puts "-- closures, binding, eval"
show("closure") { f = -> { [a, b] rescue :none }; a = b = 0; g = -> { [a, b] }; a, b = [1, 2]; g.call }
show("written from a block") { a = b = c = 0; 1.times { a, (b, *c) = [1, [2, 3]] }; [a, b, c] }
show("from two blocks out") { a = b = 0; 1.times { 1.times { a, b = [b + 1, 5] } }; [a, b] }
show("binding") { a, b = [1, 2]; bi = binding; a, b = [3, 4]; [bi.local_get(:a), bi.local_get(:b)] rescue [bi.local_variable_get(:a), bi.local_variable_get(:b)] }
show("binding writes") { bi = binding; bi.eval("p1, p2 = [1, 2]"); bi.eval("p2, p1 = p1, p2; [p1, p2]") }
show("eval") { a = b = 0; eval("a, *b = [1, 2, 3]"); [a, b] }
show("instance_eval") { o = Object.new; o.instance_eval("@a, @b = [1, 2]"); o.instance_variables.map { |v| o.instance_variable_get(v) } }
show("define_method") { c = Class.new { define_method(:m) { |(a, b), c| [a, b, c] } }; c.new.m([1, 2], 3) }

puts "-- part-way"
class Stops
  def ok=(v)
    log([:ok, v])
  end
  def bad=(v)
    raise("stopped at #{v}")
  end
  def out=(v)
    throw(:out, v)
  end
end
show("raise") { s = Stops.new; a = b = 0; begin; a, s.ok, s.bad, b = [1, 2, 3, 4]; rescue => e; end; [a, b, e.message] }
show("throw") { s = Stops.new; a = b = 0; r = catch(:out) { a, s.out, b = [1, 2, 3] }; [a, b, r] }
show("raise in a group") { s = Stops.new; a = b = 0; begin; a, (s.bad, b) = [1, [2, 3]]; rescue; end; [a, b] }
show("ensure") { s = Stops.new; begin; a, s.bad = [1, 2]; ensure; log([:ensure, a]); end }
show("break in the value") { [1, 2].each { |x| a, b = [x, x && (break :broke)] } }
show("next in the value") { [1, 2].map { |x| a, b = x && (next x * 2); a } }
show("break from a loop") { i = 0; while true; a, b = (i += 1; i > 2 ? (break [a, b]) : [i, i]); end }
show("value raises") { r = Sink.new; r[log(:i)], a = raise("value") }
show("modifier rescue") { a, b = raise("x") rescue [1, 2]; [a, b] }
show("many in a loop") { t = 0; 5000.times { |i| a, *b, c = [i, 1, 2, 3]; t += a + b.sum + c }; t }

puts "-- wide"
show("wide") { n = 300; eval("#{(0...n).map { |i| "w#{i}" }.join(", ")} = (0...#{n}).to_a; [w0, w127, w128, w299]") }
show("wide, few values") { n = 300; eval("#{(0...n).map { |i| "w#{i}" }.join(", ")} = [1]; [w0, w1, w299]") }
show("wide splat") { n = 300; eval("w0, *r, #{(1...n).map { |i| "w#{i}" }.join(", ")} = (0...400).to_a; [w0, r.size, r[0], w1, w299]") }
