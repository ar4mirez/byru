# `&:name`, and a Proc made by `Symbol#to_proc`: what it calls, with what, and
# what a program can see of it.
def t(name) = puts("#{name}: #{yield.inspect}")
def raised = yield && nil rescue "#{$!.class}: #{$!.message.sub(/0x\h+/, "0x")}"
def made(&block) = block

class Foo
  attr_reader :read
  attr_writer :written
  def initialize(n = 1) = @read = n
  def plain = [:plain, @read]
  def opt(a = 1, *rest, k: 2, **more, &block) = [a, rest, k, more, block&.call]
  def two(a, b) = [a, b]
  def key(k:) = k
  def given = block_given?
  def returns = (return 3; 4)
  define_method(:defined) { |a = 5| [a, @read] }
  alias other plain
  alias_method :read_again, :read
  private def hidden = 1
  protected def guarded = 1
end
class Ghost
  def method_missing(name, *args, **keywords, &block) = [name, args, keywords, block&.call]
end
class Half
  def respond_to_missing?(name, all) = name == :yes
  def method_missing(name, *args) = name == :yes ? [:yes, args] : super
end
class Bare < BasicObject
  def plain = :bare
end

foos = [Foo.new, Foo.new(2)]
%i[plain read defined other read_again opt given returns object_id].each do |name|
  next t(name) { foos.map(&name) == foos.map { |foo| foo.__send__(name) } } if name == :object_id
  t(name) { foos.map(&name) }
end
%i[hidden guarded missing two key].each do |name|
  t(name) { raised { foos.map(&name) } }
  t("#{name} called") { raised { name.to_proc.call(foos[0]) } }
end
t("writer") { :written=.to_proc.call(foos[0], 4) }
t("ghost") { [Ghost.new].map(&:boo) + [:hey.to_proc.call(Ghost.new, 1, a: 2) { 3 }] }
t("half") { [[Half.new].map(&:yes), raised { [Half.new].map(&:no) }] }
t("bare") { [Bare.new].map(&:plain) }
t("bare missing") { raised { [Bare.new].map(&:nothing) } }
t("nil") { [nil, true, 1.5, :a, "b", 2**70].map(&:to_s) }
t("mixed") { [1, "b", :c, [4, 5], {a: 1}, 2..3].map(&:size) rescue $!.message }
t("classes") { 3.times.flat_map { (1..10).map { |i| Class.new { define_method(:v) { i } }.new }.map(&:v) }.tally }
t("compiled classes") { o = (1..10).map { |i| Class.new { class_eval "def v = #{i}" }.new }; 3.times.map { o.map(&:v) }.uniq }

# What a yield passes.
def yields(*args, **keywords) = yield(*args, **keywords)
def one(a) = yield(a)
def two(a, b) = yield(a, b)
def three(a, b, c) = yield(a, b, c)
def none = yield
def keyed(a) = yield(a, k: 9)
def hashed(a, h) = yield(a, h)
t("array") { one([1, 2, 3], &:size) }
t("two") { [two(5, 2, &:-), two(foos[0], 7, &:opt), raised { two(foos[0], 7, &:two) }] }
t("three") { three(foos[0], 7, 8, &:opt) }
t("none") { raised { none(&:size) } }
t("keyed") { keyed(foos[0], &:opt) }
t("hash") { hashed(foos[0], {k: 3}, &:opt) }
t("splat") { [yields(foos[0], 1, 2, &:opt), yields(foos[0], k: 5, z: 6, &:opt), raised { yields(&:opt) }] }
t("with index") { raised { foos.each_with_index.map(&:plain) } }
t("with index *") { %w[a b].each_with_index.map(&:*) }
t("inject") { [[1, 2, 3].inject(&:+), [1, 2, 3].inject(10, &:*), ["a", "b"].inject(&:+), [[1], [2]].sum([], &:itself)] }
t("hash methods") do
  h = {a: 1, b: nil}
  [h.map(&:first), h.any?(&:last), h.sort_by(&:size), h.group_by(&:size), h.min_by(&:size), h.to_a.to_h(&:itself),
   h.find(&:empty?), h.sum(&:size), h.transform_values(&:to_s), h.transform_keys(&:to_s), h.filter_map(&:last)]
end
t("hash two") { raised { {a: 1}.select(&:==) } || {a: 1}.reject(&:==) }
t("enumerable") { [%w[bb a].sort_by(&:size), %w[bb a cc].group_by(&:size), [3, 1].max_by(&:-@), [1, 2].partition(&:odd?), [[1, 2]].each_entry.map(&:sum), (1..4).each_slice(2).map(&:sum), [1, nil].count(&:nil?), %w[a b].to_h { [_1, 1] }.sum(&:last)] }
t("strings") { ["abc".gsub(/b/, &:upcase), "a-b".each_char.map(&:ord), "x".then(&:upcase), "x".tap(&:upcase)] }
t("lazy") { (1..).lazy.map(&:succ).select(&:even?).first(2) }
t("match") { [:sub.to_proc.call("abc", /b/) { $~[0] * 2 }, raised { :sub.to_proc.call("abc") }.sub(/, expected.*/, "")] }

# What is called leaves by.
class Foo
  def throws = throw(:out, 6)
  def raises = raise("no")
  def breaks = [1, 2].each { |x| break x * 10 }
end
t("throw") { catch(:out) { foos.each(&:throws) } }
t("raise") { raised { foos.each(&:raises) } }
t("break") { foos.map(&:breaks) }
t("frames") do
  foos.each(&:raises)
rescue => e
  e.backtrace.map { |line| line[/in '.*'/] }.first(3)
end
class Foo
  def callers = caller(0, 3).map { |line| line[/in '.*'/] }
  def named = __method__
  def deeper = [self].each(&:deeper)
end
t("caller") { foos.map(&:callers).uniq }
t("caller called") { :callers.to_proc.call(foos[0]) }
t("name") { foos.map(&:named) }
t("deep") { begin; foos[0].deeper; rescue SystemStackError => e; e.message; end }
t("error") { begin; :zork.to_proc.call(3, 4); rescue NoMethodError => e; [e.receiver, e.name, e.args]; end }

# A Proc as its caller's own send.
def scoped = [(x = 41; :instance_eval.to_proc.call(5, "x + 1")), :__send__.to_proc.call(self, :__method__), :__send__.to_proc.call(self, :block_given?)]
t("scope") { scoped {} }

# As an object.
up = :upcase.to_proc
t("calls") { [up.call("a"), up.("a"), up["a"], up.yield("a"), up === "a", :opt.to_proc.call(foos[0], 1, 2, k: 3, z: 4) { 5 }] }
t("no receiver") { [raised { up.call }, raised { up.() }, raised { up.curry[] }].uniq }
t("shape") { [up.arity, up.lambda?, up.parameters, up.parameters(lambda: false), up.source_location, up.inspect.sub(/0x\h+/, ""), up.class, up.frozen?] }
t("same") { [up.equal?(:upcase.to_proc), made(&:upcase).equal?(up), up == :upcase.to_proc, up.eql?(:upcase.to_proc), up == :downcase.to_proc, up.hash == :upcase.to_proc.hash, up.hash == :downcase.to_proc.hash] }
t("key") { {:upcase.to_proc => 1}[made(&:upcase)] }
t("made") { [Proc.new(&:upcase), proc(&:upcase), lambda(&:upcase)].map { |made| made.equal?(up) } }
t("copies") { [up.dup, up.clone].map { |copy| [copy.equal?(up), copy == up, copy.hash == up.hash, copy.call("a"), ["a"].map(&copy), copy.lambda?] } }
t("subclass") { k = Class.new(Proc); made = k.new(&:upcase); [made.class == k, made == up, made.call("a"), made.arity] }
t("compose") { [(up >> :to_sym.to_proc).call("a"), (up << :to_s.to_proc).call(:a), up.curry.call("a"), :+.to_proc.curry(2)[1][2]] }
t("binding") { raised { up.binding } }
t("instance_exec") { [foos[0].instance_exec("a", &:upcase), raised { foos[0].instance_exec(&:upcase) }, 5.instance_eval(&:succ), String.class_exec("b", &:upcase)] }
t("ivars") { :kept.to_proc.instance_variable_set(:@a, 1); [:kept.to_proc.instance_variable_get(:@a), made(&:kept).instance_variables] }
t("frozen") { :cold.to_proc.freeze; [made(&:cold).frozen?, [].map(&:cold)] }
t("marshal") { raised { Marshal.dump(up) } }
t("shareable") { Ractor.shareable?(up) }
t("collected") { id = :gone.to_proc.object_id; 3.times { GC.start }; id == :gone.to_proc.object_id }
class Foo
  define_method(:shouts, &:upcase)
  define_method(:itself_by, &:itself)
end
t("define_method") { [foos[0].shouts("a"), raised { foos[0].shouts }, foos[0].itself_by(3)] }
class Base
  def self.setup = (@ready = true; 42)
  def self.ready = @ready
end
t("Class.new") { made = Class.new(Base, &:setup); [made.class, made.superclass, made.ready, Base.ready] }
t("Module.new") { made = Module.new(&:name); [made.class, made.name] }
t("new missing") { [raised { Class.new(&:nope) }, raised { Module.new(&:nope) }] }
t("Struct.new") { made = Struct.new(:a, &:name); [made.superclass, made.new(1).a] }
t("threads") { [Thread.new("a", &:upcase).value, Fiber.new(&:upcase).resume("b"), 4.times.map { |i| Thread.new { (1..50).map(&:succ).sum + i } }.map(&:value)] }
t("enumerator") { Enumerator.new { |y| y << 1; y << 2 }.map(&:succ) }
t("nested") { :call.to_proc.call(:call.to_proc, :succ.to_proc, 1) }
t("nested deep") { ([:call.to_proc] * 20).push(:succ.to_proc, 1).then { |first, *rest| first.call(*rest) } }
t("trace") do
  seen = []
  TracePoint.new(:call, :return) { |x| seen << [x.event, x.method_id] }.enable { foos.map(&:plain); :plain.to_proc.call(foos[0]) }
  seen
end

t("ractors") do
  4.times.map do |i|
    Ractor.new(i, foos[0].read) do |n, read|
      [n, [1, 2].map(&:succ), :succ.to_proc.call(n), (1..200).map(&:to_s).sum(&:size), [read].map(&:"only_here#{n}")] rescue [n, $!.message]
    end
  end.map(&:value)
end

# Other objects' `to_proc` are asked still.
class Times; def to_proc = proc { |x| x * 3 }; end
t("other") { [[1, 2].map(&Times.new), [1].map(&2.method(:+)), [1].map(&{1 => 2}), raised { [1].map(&3) }] }
