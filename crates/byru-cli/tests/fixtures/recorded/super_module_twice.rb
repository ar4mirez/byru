# `super` from a module that an object's ancestors have more than once: each
# goes on from the place it was reached at, however it was written.
$calls = 0
def t(label)
  $calls = 0
  r = begin
    yield.inspect
  rescue StandardError, SystemStackError
    "#{$!.class}: #{$!.message[0, 90]}"
  end
  puts "#{label}: #{r.gsub(/0x[0-9a-f]+/, 'XX')}"
end
def enough! = ($calls += 1) > 50 && raise("no end")

module M
  def plain(x) = (enough!; "M(" + super(x) + ")")
  def bare(x, k: 1, &b) = (enough!; "M(" + super + ")")
  def in_block(x) = (enough!; "M(" + [x].map { |y| super(y) }.first + ")")
  def in_nested(x) = (enough!; "M(" + [x].map { |y| [y].map { |z| super(z) }.first }.first + ")")
  def in_lambda(x) = (enough!; "M(" + -> { super(x) }.call + ")")
  def in_ensure(x)
    enough!
    begin
      x
    ensure
      r = super
    end
    "M(#{r})"
  end
  def in_eval(x) = (enough!; "M(" + eval("super(x)") + ")")
  def later(x) = (enough!; q = proc { super(x) }; [q, *super(x)])
  def fiber(x) = (enough!; "M(" + Fiber.new { super(x) }.resume + ")")
  def thread(x) = (enough!; "M(" + Thread.new { super(x) }.value + ")")
  def asked = (enough!; [defined?(super), *(super if defined?(super))])
  def missing(x) = (enough!; super)
  define_method(:defined) { |x| enough!; "M(" + super(x) + ")" }
  define_method(:defined_block) { |x| enough!; "M(" + [x].map { |y| super(y) }.first + ")" }
  def aliased(x) = (enough!; "M(" + super + ")")
  alias other aliased
  def again(x) = (enough!; "M(" + super + (x > 0 ? again(x - 1) : "") + ")")
  def initialize(x) = (enough!; super; (@seen ||= []) << :M)
end
class Base
  %i[plain in_block in_nested in_lambda in_ensure in_eval fiber thread defined defined_block aliased other again].each do |name|
    define_method(name) { |x| "Base#{x}" }
  end
  def bare(x, k: 0, &b) = "Base#{x}#{k}#{b&.call}"
  def later(x) = [proc { "Base#{x}" }]
  def initialize(x) = @seen = [x]
end
# The superclass gets the module after its subclass has it, as a class of an
# app that is there before a library extends Object does.
class Mid < Base; end
class Low < Mid; end
class Low; include M; end
class Mid; include M; end
p Low.ancestors.take(5)
low = Low.new(7)
t(:new) { low }
%i[plain in_block in_nested in_lambda in_ensure in_eval fiber thread defined defined_block aliased other again].each do |name|
  t(name) { low.public_send(name, 1) }
  t("#{name} of the superclass") { Mid.new(0).public_send(name, 1) }
end
t(:bare) { low.bare(1, k: 2) { 3 } }
t(:later) do
  answers, procs = [], low.later(1)
  while (q = procs.shift)
    Array === (r = q.call) ? procs.concat(r) : answers << r
  end
  answers
end
t(:asked) { low.asked }
t(:missing) { low.missing(1) }
t("plain again") { 3.times.map { low.plain(_1) } }

# Three places, and one of them with a method of the class's own between.
class Lowest < Low; def plain(x) = "Lowest(" + super + ")"; end
Lowest.prepend M
t("three places") { [Lowest.ancestors.take(6), Lowest.new(1).plain(1), Lowest.new(2)] }

# On a singleton class, and on a class's own.
one = Mid.new(3)
one.singleton_class.prepend M
t("singleton") { [one.plain(1), one.in_block(1), one.aliased(1)] }
class Base; def self.made(x) = "made#{x}"; end
module N; def made(x) = (enough!; "N(" + super + ")"); end
Low.extend N
Base.extend N
Mid.extend N
t("class methods") { [Low.made(1), Mid.made(1), Base.made(1)] }

# `method_missing`, `respond_to_missing?` and `to_s`, which the core calls.
module Asks
  def method_missing(name, *) = (enough!; [:asks, *super])
  def respond_to_missing?(name, all) = (enough!; name == :yes || super)
  def to_s = (enough!; "asks " + super)
end
class Top
  def method_missing(name, *) = [name]
  def to_s = "top"
end
class Under < Top; end
Under.include Asks
Top.prepend Asks
t("method_missing") { Under.new.nothing }
t("respond_to?") { [Under.new.respond_to?(:yes), Under.new.respond_to?(:no)] }
t("to_s") { "#{Under.new}" }

# An entry of a class between the two places that stands in for the module's
# method goes on from the place after that class.
def hier(visibility)
  m = Module.new { def m(s = []) = (enough!; defined?(super) ? super(s + [:M]) : s + [:M, :end]) }
  base = Class.new; c = Class.new(base); d = Class.new(c) { include m }
  base.include(m)
  visibility.call(c)
  d
end
t("public") { hier(->(c) { c.send(:public, :m) }).new.m }
t("private") { hier(->(c) { c.send(:private, :m) }).new.m }
t("alias foo") { hier(->(c) { c.send(:alias_method, :foo, :m) }).new.foo }
t("alias m of m") { hier(->(c) { c.send(:alias_method, :m, :m) }).new.m }
t("plain") { hier(->(c) {}).new.m }
t("super_method of alias foo") { hier(->(c) { c.send(:alias_method, :foo, :m) }).new.method(:foo).super_method }
