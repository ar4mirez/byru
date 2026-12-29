# What a block does with one object whose class has `to_ary`, or may answer it
# some other way: which parameter lists spread it, what is asked, how often and
# in which order, and what each way into a block gives.
#
# A TypeError's text is ruby/spec's here, 4.1's "into Array", where 4.0.9 says
# "to Array".

class Pair
  def initialize(*items) = @items = items
  def to_ary = ($asked += 1; @items)
  def inspect = "pair"
end

$asked = 0

def show(label)
  $asked = 0
  value = begin
    yield
  rescue Exception => e
    "#{e.class}: #{e.message.lines.first.chomp.sub(" to Array", " into Array")}"
  end
  puts "#{label}: #{value.inspect} asked=#{$asked}"
end

def give(*args, **keywords, &block) = keywords.empty? ? yield(*args) : yield(*args, **keywords)
def one(object) = yield(object)

pair = Pair.new(1, 2, 3)

puts "== parameter lists"
{
  "|a|" => proc { |a| a },
  "|a,|" => proc { |a,| a },
  "|a, b|" => proc { |a, b| [a, b] },
  "|a, b, c, d|" => proc { |a, b, c, d| [a, b, c, d] },
  "|*a|" => proc { |*a| a },
  "|a, *b|" => proc { |a, *b| [a, b] },
  "|a = 5, *b, k: 9|" => proc { |a = 5, *b, k: 9| [a, b, k] },
  "|a = 5, b = 6, *c|" => proc { |a = 5, b = 6, *c| [a, b, c] },
  "|a = 5, *b, c|" => proc { |a = 5, *b, c| [a, b, c] },
  "|a, *|" => proc { |a, *| a },
  "|*a, b|" => proc { |*a, b| [a, b] },
  "|*, b|" => proc { |*, b| b },
  "|a = 5|" => proc { |a = 5| a },
  "|a = 5, b = 6|" => proc { |a = 5, b = 6| [a, b] },
  "|a, b = 6|" => proc { |a, b = 6| [a, b] },
  "|a = 5, b|" => proc { |a = 5, b| [a, b] },
  "|a = 5, *b|" => proc { |a = 5, *b| [a, b] },
  "|a, b = 5, *c, d|" => proc { |a, b = 5, *c, d| [a, b, c, d] },
  "|(a, b)|" => proc { |(a, b)| [a, b] },
  "|(a, b), c|" => proc { |(a, b), c| [a, b, c] },
  "|a, (b, c)|" => proc { |a, (b, c)| [a, b, c] },
  "|a, b: 9|" => proc { |a, b: 9| [a, b] },
  "|a, **k|" => proc { |a, **k| [a, k] },
  "|a, b, k: 9|" => proc { |a, b, k: 9| [a, b, k] },
  "|a, b, **k|" => proc { |a, b, **k| [a, b, k] },
  "|a, *b, k: 9|" => proc { |a, *b, k: 9| [a, b, k] },
  "|a, b, **nil|" => proc { |a, b, **nil| [a, b] },
  "|*a, **k|" => proc { |*a, **k| [a, k] },
  "|a, b, &c|" => proc { |a, b, &c| [a, b, c] },
  "|a, &c|" => proc { |a, &c| [a, c] },
  "|a, b; c|" => proc { |a, b; c| [a, b, c] },
  "_1" => proc { _1 },
  "_2" => proc { [_1, _2] },
  "_3 alone" => proc { _3 },
  "it" => proc { it },
  "none" => proc { :none },
  "lambda |a, b|" => lambda { |a, b| [a, b] },
  "lambda |a|" => lambda { |a| a },
  "lambda |a, *b|" => lambda { |a, *b| [a, b] },
}.each do |name, block|
  show("#{name} call") { block.call(pair) }
  show("#{name} ()") { block.(pair) }
  show("#{name} []") { block[pair] }
  show("#{name} ===") { block === pair }
  show("#{name} yield") { one(pair, &block) }
  show("#{name} yield splat") { give(pair, &block) }
  show("#{name} two") { block.call(pair, 7) }
  show("#{name} an Array") { block.call([1, 2, 3]) }
end

puts "== keywords in the call"
show("a b k") { proc { |a, b, k: 9| [a, b, k] }.call(pair, k: 1) }
show("a b k yield") { give(pair, k: 1) { |a, b, k: 9| [a, b, k] } }
show("a b k array") { proc { |a, b, k: 9| [a, b, k] }.call([1, 2], k: 1) }
show("a b **k") { proc { |a, b, **k| [a, b, k] }.call(pair, k: 1) }
show("a b **k array") { proc { |a, b, **k| [a, b, k] }.call([1, 2], k: 1) }
show("a b, no keywords") { proc { |a, b| [a, b] }.call(pair, k: 1) }
show("a b k missing") { proc { |a, b, k:| [a, b, k] }.call(pair) }
show("a b k missing yield") { one(pair) { |a, b, k:| [a, b, k] } }
show("a b k unknown") { proc { |a, b, k: 1| [a, b, k] }.call(pair, z: 1) }
show("a b **nil") { proc { |a, b, **nil| [a, b] }.call(pair, z: 1) }

puts "== what to_ary answers"
class Answers
  def initialize(answer) = @answer = answer
  def to_ary = @answer
  def inspect = "answers"
end
class Sub < Array; end
[nil, [], [nil], [[1, 2], 3], Sub[4, 5], false, 1, "text", {a: 1}, Object, Pair.new(1)].each do |answer|
  show("answer #{answer.inspect}") { one(Answers.new(answer)) { |a, b| [a, b] } }
  show("answer #{answer.inspect}, rest") { one(Answers.new(answer)) { |a, *b| [a, b] } }
end
show("nested") { one(Answers.new([Answers.new([1, 2]), 3])) { |(a, b), c| [a, b, c] } }
show("an Array of one") { one([Answers.new([1, 2])]) { |a, b| [a, b] } }

puts "== how it is asked"
class Loud
  def self.kind(&body) = Class.new(self, &body)
  def log(*what) = ($log << what.map { |each| each.is_a?(Array) ? each : each.inspect }.join(" "))
end
def asked(label, object)
  $log = []
  value = begin
    one(object) { |a, b| [a.equal?(object) ? :whole : a, b] }
  rescue Exception => e
    "#{e.class}: #{e.message.lines.first.chomp.gsub(/0x\h+/, "XX")}"
  end
  puts "#{label}: #{value.inspect} #{$log.inspect}"
end
asked("private", Loud.kind { private def to_ary = (log(:to_ary); [1, 2]) }.new)
asked("protected", Loud.kind { protected def to_ary = (log(:to_ary); [1, 2]) }.new)
asked("singleton", Loud.new.tap { |o| def o.to_ary = (log(:to_ary); [1, 2]) })
asked("undefined", Loud.kind { def to_ary = 1; undef_method :to_ary }.new)
asked("arity", Loud.kind { def to_ary(x) = [1, 2] }.new)
asked("optional", Loud.kind { def to_ary(x = 5) = [x, 2] }.new)
asked("define_method", Loud.kind { define_method(:to_ary) { log(:to_ary); [1, 2] } }.new)
asked("attr_reader", Loud.kind { attr_reader :to_ary; def initialize = @to_ary = [1, 2] }.new)
asked("alias", Loud.kind { def items = [1, 2]; alias to_ary items }.new)
asked("respond_to? no", Loud.kind { def respond_to?(*a) = (log(:respond_to?, *a); false); def to_ary = [1, 2] }.new)
asked("respond_to? yes", Loud.kind { def respond_to?(*a) = (log(:respond_to?, *a); true); def to_ary = [1, 2] }.new)
asked("respond_to? yes, no to_ary", Loud.kind { def respond_to?(*a) = (log(:respond_to?, *a); true) }.new)
asked("respond_to? of one", Loud.kind { def respond_to?(a) = (log(:respond_to?, a); true); def to_ary = [1, 2] }.new)
asked("respond_to? raises", Loud.kind { def respond_to?(*a) = raise("no") }.new)
asked("respond_to_missing? no", Loud.kind { def respond_to_missing?(*a) = (log(:missing?, *a); false) }.new)
asked("respond_to_missing? super", Loud.kind { def respond_to_missing?(*a) = (log(:missing?, *a); super) }.new)
asked("respond_to_missing? yes alone", Loud.kind { def respond_to_missing?(*a) = (log(:missing?, *a); true) }.new)
asked("respond_to_missing? raises", Loud.kind { def respond_to_missing?(*a) = raise("no") }.new)
asked("respond_to_missing? and to_ary", Loud.kind { def respond_to_missing?(*a) = (log(:missing?, *a); true); def to_ary = [1, 2] }.new)
asked("both missing", Loud.kind {
  def respond_to_missing?(*a) = (log(:missing?, *a); true)
  def method_missing(*a) = (log(:method_missing, *a); [1, 2])
}.new)
asked("missing? no, method_missing", Loud.kind {
  def respond_to_missing?(*a) = (log(:missing?, *a); false)
  def method_missing(*a) = (log(:method_missing, *a); [1, 2])
}.new)
asked("method_missing", Loud.kind { def method_missing(*a) = (log(:method_missing, *a); [1, 2]) }.new)
asked("method_missing super", Loud.kind { def method_missing(*a) = (log(:method_missing, *a); super) }.new)
asked("method_missing nil", Loud.kind { def method_missing(*a) = (log(:method_missing, *a); nil) }.new)
asked("method_missing raises", Loud.kind { def method_missing(*a) = raise("no") }.new)
asked("method_missing NoMethodError, promised", Loud.kind {
  def respond_to_missing?(*a) = (log(:missing?, *a); true)
  def method_missing(*a) = (log(:method_missing, *a); super)
}.new)
bare = Class.new(BasicObject)
one(bare.new) { |a, b| puts "BasicObject: #{bare === a} #{b.inspect}" }
one(Class.new(BasicObject) { def to_ary = [1, 2] }.new) { |a, b| puts "BasicObject to_ary: #{[a, b]}" }
one(Class.new(BasicObject) { def method_missing(*a) = [a, 2] }.new) { |a, b| puts "BasicObject method_missing: #{[a, b]}" }
[1, nil, true, :s, "s", 1.5, 1..2, {a: 1}, Object, Struct.new(:x, :y).new(1, 2), 2**70].each do |plain|
  one(plain) { |a, b| puts "plain: #{a.equal?(plain)} #{b.inspect}" }
end
one("a1".match(/(a)(1)/)) { |a, b| puts "MatchData: #{a.class} #{b.inspect}" }

# What Active Support's `string_inquirer_test` leaves behind it: every String
# has to be asked from then on.
class String
  def respond_to_missing?(name, all = false) = ($asked += 1; super)
end
show("a String") { one("text") { |a, b| [a, b] } }
show("a String, rest") { one("text") { |a, *b| [a, b] } }
require "tmpdir"
puts "Dir.mktmpdir: #{Dir.mktmpdir { |dir| Dir.exist?(dir) }}"
class String
  remove_method :respond_to_missing?
end
show("a String again") { one("text") { |a, b| [a, b] } }

puts "== ways into a block"
two = -> { Pair.new(1, 2) }
S = Struct.new(:left, :right)
show("each") { out = []; [two.()].each { |a, b| out << [a, b] }; out }
show("map") { [two.(), two.()].map { |a, b| [a, b] } }
show("each_with_index") { out = []; [two.()].each_with_index { |a, b| out << [a, b] }; out }
show("each_with_index nested") { out = []; [two.()].each_with_index { |(a, b), c| out << [a, b, c] }; out }
show("each_with_object nested") { [two.()].each_with_object([]) { |(a, b), c| c << a << b } }
show("inject") { [two.(), two.()].inject { |a, b| [a, b] } }
show("inject nested") { [two.()].inject(0) { |sum, (a, b)| sum + a + b } }
show("select") { [two.()].select { |a, b| b == 2 } }
show("reject") { [two.()].reject { |a, b| b == 2 } }
show("find") { [two.()].find { |a, b| b == 2 } }
show("find_index") { [two.()].find_index { |a, b| b == 2 } }
show("partition") { [two.()].partition { |a, b| b == 2 } }
show("group_by") { [two.()].group_by { |a, b| b } }
show("flat_map") { [two.()].flat_map { |a, b| [b, a] } }
show("filter_map") { [two.()].filter_map { |a, b| b } }
show("sort_by") { [two.(), two.()].sort_by { |a, b| b } }
show("min_by") { [two.(), two.()].min_by { |a, b| b } }
show("max_by") { [two.(), two.()].max_by { |a, b| b } }
show("sum") { [two.()].sum { |a, b| a + b } }
show("count") { [two.()].count { |a, b| b == 2 } }
show("any?") { [two.()].any? { |a, b| b == 2 } }
show("all?") { [two.()].all? { |a, b| b == 2 } }
show("none?") { [two.()].none? { |a, b| b == 2 } }
show("to_h") { [two.()].to_h { |a, b| [a, b] } }
show("uniq") { [two.(), two.()].uniq { |a, b| b } }
show("take_while") { [two.()].take_while { |a, b| b == 2 } }
show("each_slice") { out = []; [two.(), 3].each_slice(2) { |(a, b), c| out << [a, b, c] }; out }
show("each_entry") { out = []; [two.()].each_entry { |a, b| out << [a, b] }; out }
show("zip") { out = []; [two.()].zip([3]) { |(a, b), c| out << [a, b, c] }; out }
show("reverse_each") { out = []; [two.()].reverse_each { |a, b| out << [a, b] }; out }
show("delete_if") { [two.()].delete_if { |a, b| b == 2 } }
show("Array.new") { Array.new(1) { |a, b| [a, b] } }
show("Hash#each") { out = []; {two.() => two.()}.each { |a, b| out << [a.class, b.class] }; out }
show("Hash#each nested") { out = []; {1 => two.()}.each { |a, (b, c)| out << [a, b, c] }; out }
show("Hash#map nested") { {1 => two.()}.map { |a, (b, c)| [a, b, c] } }
show("Hash#each_value") { out = []; {1 => two.()}.each_value { |a, b| out << [a, b] }; out }
show("Hash#transform_values") { {1 => two.()}.transform_values { |a, b| [a, b] } }
show("Struct#each") { out = []; S.new(two.(), 5).each { |a, b| out << [a, b] }; out }
show("Struct#each_pair") { out = []; S.new(two.(), 5).each_pair { |a, (b, c)| out << [a, b, c] }; out }
show("Enumerator") { out = []; [two.()].each.each { |a, b| out << [a, b] }; out }
show("Enumerator.new") { out = []; Enumerator.new { |y| y << two.(); y.yield(two.()) }.each { |a, b| out << [a, b] }; out }
show("with_index") { [two.()].map.with_index { |(a, b), c| [a, b, c] } }
show("Lazy map") { [two.()].lazy.map { |a, b| [a, b] }.to_a }
show("Lazy select") { [two.()].lazy.select { |a, b| b == 2 }.to_a }
show("Enumerable") { Class.new { include Enumerable; def each = yield(Pair.new(1, 2)) }.new.map { |a, b| [a, b] } }
show("instance_eval") { two.().instance_eval { |a, b| [a, b] } }
show("instance_exec") { 5.instance_exec(two.()) { |a, b| [self, a, b] } }
show("class_eval") { Class.new { def self.to_ary = [1, 2] }.class_eval { |a, b| [a, b] } }
show("class_exec") { String.class_exec(two.()) { |a, b| [self, a, b] } }
show("define_method") { Class.new { define_method(:m) { |a, b| [a, b] } }.new.m(two.()) }
show("define_method of a proc") { block = proc { |a, b = 3| [a.class, b] }; Class.new { define_method(:m, &block) }.new.m(two.()) }
show("tap") { out = nil; two.().tap { |a, b| out = [a, b] }; out }
show("then") { two.().then { |a, b| [a, b] } }
show("Symbol proc") { [two.()].map(&:class) }
show("Method proc") { def self.m1(a) = a.class; [two.()].map(&method(:m1)) }
show("Method proc of two") { def self.m2(a, b) = [a, b]; [two.()].map(&method(:m2)) }
show("Method proc optional") { def self.m3(a, b = 0) = [a.class, b]; [two.()].map(&method(:m3)) }
show("lambda") { [two.()].map(&->(a, b) { [a, b] }) }
show("lambda(&proc)") { block = proc { |a, b| [a, b] }; one(two.(), &lambda(&block)) }
show("curry") { proc { |a, b| [a, b] }.curry(1)[two.()] }
show(">>") { (proc { two.() } >> proc { |a, b| [a, b] }).call }
show("catch") { catch(two.()) { |a, b| [a, b] } }
show("loop value") { Fiber.new { |a, b| [a, b] }.resume(two.()) }
show("Thread") { Thread.new(two.()) { |a, b| [a, b] }.value }
show("each in a Thread") { Thread.new { [two.()].map { |a, b| [a, b] } }.value }
show("each in a Fiber") { Fiber.new { [two.()].map { |a, b| [a, b] } }.resume }
show("Class.new") { out = nil; k = Class.new { |a, b| out = [a.class, b] }; out }
show("Class.new with to_ary") {
  out = nil
  parent = Class.new { def self.to_ary = [:one, :two]; def self.inherited(k) = ($heard = k.superclass.equal?(self)) }
  klass = Class.new(parent) { |a, b| out = [a, b, self.superclass.equal?(parent)]; def z = 1 }
  [out, klass.new.z, $heard]
}
show("Struct.new") { out = nil; Struct.new(:x) { |a, b| out = [a.class, b] }; out }
show("gsub") { "ab".gsub(/a/) { |a, b| [a, b].inspect } }
show("Hash.new") { Hash.new { |h, (a, b)| [a, b] }[two.()] }
show("Comparable sort") { [two.(), two.()].sort { |(a, b), (c, d)| b <=> d } }
show("each_cons") { out = []; [two.(), 3].each_cons(2) { |(a, b), c| out << [a, b, c] }; out }
show("ObjectSpace-free chunk_while") { [two.(), two.()].chunk_while { |(a, b), (c, d)| b == d }.to_a.size }
show("for") { out = []; for a, b in [two.()] do out << [a, b] end; out }
