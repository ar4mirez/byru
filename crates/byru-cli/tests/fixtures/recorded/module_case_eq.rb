# `Module#===` where it is called, in a `case`, an `in` and a `rescue`, for
# every kind of module and object, and with every way a program has to put a
# `===` of its own in the way, before and after each site has run (#131).
def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message}"
  end
  puts "#{name}: #{answer.inspect}"
end

# One site of each kind, asked about everything below.
def sent(mod, object) = mod === object
def cased(mod, object)
  case object
  when mod then true
  else false
  end
end
def matched(mod, object)
  case object
  in ^mod then true
  else false
  end
end
def splatted(mod, object)
  case object
  when *[mod] then true
  else false
  end
end
def rescued(mod, object)
  begin
    raise object
  rescue mod
    true
  end
rescue Exception => error
  error.equal?(object) ? false : "#{error.class}: #{error.message}"
end
def rescued_list(mod, object)
  begin
    raise object
  rescue *[mod]
    true
  end
rescue Exception => error
  error.equal?(object) ? false : "#{error.class}: #{error.message}"
end
def every(mod, object)
  sites = [sent(mod, object), cased(mod, object), matched(mod, object), splatted(mod, object)]
  sites.push(rescued(mod, object), rescued_list(mod, object)) if (Exception === object)
  sites
end

module Walks; end
module Swims; end
class Animal; include Walks; end
class Duck < Animal; end
class Bare < BasicObject; end
class BareWalker < BasicObject; include ::Walks; end
class Liar
  def is_a?(_) = true
  def kind_of?(_) = true
  def instance_of?(_) = true
  def class = String
end
class Oops < StandardError; end
class Loud < Oops; include Walks; end

single = Animal.new
def single.quack = 1
frozen = Animal.new.freeze
objects = {
  int: 1, big: 2**70, float: 1.5, odd_float: 1e300, nil: nil, true: true, false: false, sym: :a, dsym: "a b".to_sym,
  str: "s", frozen_str: "s".freeze, ary: [], hash: {}, range: 1..2, regexp: /a/, proc: -> {}, rational: 1r, complex: 1i,
  animal: Animal.new, duck: Duck.new, bare: Bare.new, bare_walker: BareWalker.new, liar: Liar.new, single: single, frozen: frozen,
  klass: Animal, mod: Walks, meta: Animal.singleton_class, struct: Struct.new(:a).new(1), oops: Oops.new, loud: Loud.new,
  method: 1.method(:+), main: self, enum: [1].each, thread: Thread.current, io: $stdout, time: Time.at(0), binding: binding,
}
modules = [Integer, Numeric, Float, NilClass, TrueClass, FalseClass, Symbol, String, Array, Hash, Comparable, Enumerable, Kernel, Object,
  BasicObject, Animal, Walks, Swims, Duck, Bare, Liar, Class, Module, Animal.singleton_class, single.singleton_class, StandardError, Loud, Exception, Method, IO]
objects.each do |name, object|
  yes = modules.select { |mod| every(mod, object).tap { |all| puts "#{name} #{mod}: #{all}" if all.uniq.size > 1 }.first }
  puts "#{name}: #{yes.map { |mod| mod.singleton_class? ? "singleton" : mod }.join(" ")}"
end

puts "-- modules added after the first call"
duck, animal = Duck.new, Animal.new
late = Module.new
puts [every(Swims, duck), every(late, duck), every(Swims, Oops.new)].inspect
Animal.include(Swims)
puts [every(Swims, duck), every(Swims, animal)].inspect
Duck.prepend(late)
puts [every(late, duck), every(late, animal)].inspect
animal.extend(late)
puts [every(late, animal), every(late, Animal.new)].inspect
Oops.include(Swims)
puts [every(Swims, Oops.new), every(Swims, Loud.new)].inspect
Walks.include(inner = Module.new)
puts [every(inner, duck), every(inner, Class.new { include Walks }.new)].inspect

puts "-- conditions that are no modules"
show(:rescue_one) { rescued(1, Oops.new) }
show(:rescue_nil) { rescued(nil, Oops.new) }
show(:rescue_object) { rescued(Object.new.tap { |o| def o.===(_) = true }, Oops.new) }
show(:rescue_list) { rescued_list("x", Oops.new) }
show(:case) { [cased(1, 1.0), cased("a", "a"), cased(1..3, 2), cased(/a/, "cat"), cased(->(x) { x == 3 }, 3), cased(nil, nil), cased(Object.new.tap { |o| def o.===(_) = true }, 3)] }
def many(x)
  case x
  when nil then :nil
  when Integer, Float then :number
  when "a", Symbol then :name
  when Walks then :walks
  when ->(o) { Array === o && o.empty? } then :empty
  when Array then :list
  when Exception then :error
  else :other
  end
end
puts [nil, 1, 2.0, "a", :b, Animal.new, [], [1], Oops.new, "b", Bare.new].map { |x| many(x) }.inspect
def shape(x)
  case x
  in Integer | Float => n if n > 1 then [:big, n]
  in Integer then :int
  in [String => s, *] then [:strings, s]
  in {k: Symbol => v} then [:key, v]
  in Animal then :animal
  in nil then nil
  else :none
  end
end
puts [1, 2, 2.5, ["a", 1], [1], {k: :v}, {k: 1}, Animal.new, nil].map { |x| shape(x) }.inspect
show(:arrow) { (1 => String) rescue $!.class }
show(:no_match) { (case 1; in String then 1; end) rescue $!.class }

puts "-- other ways to it"
show(:send) { [String.send(:===, "a"), String.public_send(:===, 1), String.__send__(:===, "a")] }
show(:method) { [String.method(:===).call("a"), String.method(:===).unbind.bind_call(Integer, 1), String.method(:===).owner, String.method(:===).arity] }
show(:block) { ["a", 1, :b, nil].map(&String.method(:===)) }
show(:grep) { [["a", 1, :b, nil].grep(String), ["a", 1].grep_v(String), ["a", 1].any?(Integer), [1, 2].all?(Integer), [1].none?(String), [1, "a"].partition { |x| Integer === x }] }
show(:none) { String.===() }
show(:two) { String.===(1, 2) }
show(:splat) { String.===(*["a"]) }
show(:splat_two) { String.===(*["a", 1]) }
show(:keywords) { Hash.===(a: 1) }
show(:no_keywords) { Hash.===(**{}) }
show(:with_block) { String.===("a") { raise "never" } }
show(:safe) { [String&.===("a"), nil&.===("a")] }
show(:in_a_bang) { !(String === "a") }

puts "-- a `===` of its own"
class ByDef; def self.===(other) = other == :mine || super; end
module ModDef; def self.===(other) = other == :mine; end
module Answers; def ===(other) = other == :mine ? :yes : super; end
class ByExtend; extend Answers; end
class ByPrepend; singleton_class.prepend(Answers); end
class Sub < ByDef; end
class ByMissing; class << self; undef_method :===; def method_missing(name, *args) = [name, args]; def respond_to_missing?(*) = true; end; end
class Hidden; class << self; private :===; end; end
[ByDef, ModDef, ByExtend, ByPrepend, Sub].each do |mod|
  puts "#{mod}: #{[:mine, :other, Sub.new, Sub].map { |object| every(mod, object) }.inspect}"
end
show(:missing) { [sent(ByMissing, 1), cased(ByMissing, 1)] }
show(:hidden) { sent(Hidden, 1) }
class Plain; end
puts every(Plain, :mine).inspect
def Plain.===(other) = other == :mine
puts [every(Plain, :mine), every(Plain, Plain.new)].inspect
Plain.singleton_class.remove_method(:===)
puts [every(Plain, :mine), every(Plain, Plain.new)].inspect
Plain.extend(Answers)
puts [every(Plain, :mine), every(Plain, Plain.new)].inspect
class Choosy < StandardError; end
puts [rescued(Choosy, Oops.new), rescued(Choosy, Choosy.new)].inspect
def Choosy.===(error) = Oops === error
puts [rescued(Choosy, Oops.new), rescued(Choosy, Choosy.new)].inspect
def Choosy.===(error) = raise("asked")
show(:raises) { begin; raise Oops, "x"; rescue Choosy; 1; end }

puts "-- delegators"
require "delegate"
class Wrapped < SimpleDelegator; end
class Typed < DelegateClass(Array); end
[SimpleDelegator.new("a"), Wrapped.new([1]), Typed.new([1])].each do |object|
  puts [String, Array, Delegator, SimpleDelegator, Wrapped, Typed, Kernel, Object, BasicObject].select { |mod| every(mod, object).uniq == [true] }.inspect
end
puts [every(SimpleDelegator.new(String), "a"), every(SimpleDelegator.new(String), 1)].inspect

puts "-- refined"
module Refined
  refine(Module) { def ===(other) = other == :mine ? :refined : super }
end
module Within
  using Refined
  def self.sent(mod, object) = mod === object
  def self.cased(mod, object) = case object; when mod then true; else false; end
end
2.times { puts [Within.sent(String, :mine), Within.sent(String, "a"), Within.cased(String, :mine), Within.cased(String, "a"), sent(String, :mine), cased(String, :mine)].inspect }

puts "-- traced"
def traced(name)
  seen = []
  TracePoint.new(:call) { |tp| seen << tp.method_id if tp.method_id == :=== }.enable { yield }
  puts "#{name}: #{seen.inspect}"
end
traced(:sent) { sent(String, "a") }
traced(:own) { sent(ByDef, :mine) }
traced(:own_case) { cased(ByDef, :mine) }

puts "-- replaced"
$asked = 0
class Module
  alias plain_case_eq ===
  def ===(other)
    $asked += 1
    plain_case_eq(other)
  end
end
def asked
  $asked = 0
  answers = yield
  [answers, $asked]
end
puts asked { [sent(String, "a"), sent(String, 1)] }.inspect
puts asked { [cased(String, "a"), cased(String, 1)] }.inspect
puts asked { [matched(String, "a"), matched(String, 1)] }.inspect
puts asked { begin; raise Oops; rescue ArgumentError, Oops; :rescued; end }.inspect
class Module
  def ===(other) = other.equal?(:mine) || plain_case_eq(other)
end
puts [sent(String, "a"), sent(String, :mine), cased(String, "a"), cased(String, :mine), matched(String, :mine), many(:mine)].inspect
class Module
  alias === plain_case_eq
end
puts [every(String, "a"), every(String, 1), every(Oops, Loud.new)].inspect
class Class
  def ===(other) = other.equal?(:mine) || super
end
puts [sent(String, "a"), sent(String, :mine), cased(String, :mine), sent(Walks, Animal.new), cased(Walks, Animal.new), sent(Walks, :mine)].inspect
class Class
  remove_method :===
end
puts [every(String, "a"), every(String, 1), every(Oops, Loud.new)].inspect

puts "-- replaced, and the core library's own rescues"
def rescues_inside = [(1..3).zip((1..2).each), (1..3).cover?(1.0...3.5)]
$log = []
class Module
  def ===(other)
    return plain_case_eq(other) unless Exception.plain_case_eq(other)
    $log << [self, other.class]
    false
  end
end
answers = 2.times.map { rescues_inside }
logged = $log.dup
class Module
  def ===(other) = Exception.plain_case_eq(other) ? raise("asked") : plain_case_eq(other)
end
answers += 2.times.map { rescues_inside }
class Module
  alias === plain_case_eq
end
puts answers.inspect, logged.inspect

puts "-- in Ractors"
Warning[:experimental] = false
puts 3.times.map { |i| Ractor.new(i) { |n| 50.times.map { |k| [n, "a", :b, nil][k % 4] }.map { |x| case x; when Integer then 1; when String, Symbol then 2; else (NilClass === x ? 3 : 4); end }.tally } }.map(&:value).uniq.inspect
