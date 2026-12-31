# `is_a?` and `kind_of?` for every kind of object and module, at one site
# each, and with every way a program has to put a method of its own in the
# way, before and after the site has run (#131).
def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message}"
  end
  puts "#{name}: #{answer.inspect}"
end

def isa(object, mod) = object.is_a?(mod)
def kind(object, mod) = object.kind_of?(mod)
def both(object, mod) = [isa(object, mod), kind(object, mod)]

module Walks; end
module Swims; end
class Animal; include Walks; end
class Duck < Animal; end
class Bare < BasicObject; end
class BareWalker < BasicObject; include ::Walks; include ::Kernel; end
class Liar; def class = String; def ==(_) = true; end
class Oops < StandardError; include Walks; end
single = Animal.new
def single.quack = 1
objects = {
  int: 1, big: 2**70, float: 1.5, odd_float: 1e300, nil: nil, true: true, false: false, sym: :a, dsym: "a b".to_sym,
  str: "s", ary: [], hash: {}, range: 1..2, regexp: /a/, proc: -> {}, rational: 1r, complex: 1i,
  animal: Animal.new, duck: Duck.new, bare_walker: BareWalker.new, liar: Liar.new, single: single, frozen: Animal.new.freeze,
  klass: Animal, mod: Walks, meta: Animal.singleton_class, struct: Struct.new(:a).new(1), oops: Oops.new,
  method: 1.method(:+), main: self, enum: [1].each, thread: Thread.current, io: $stdout, time: Time.at(0), binding: binding,
}
modules = [Integer, Numeric, Float, NilClass, TrueClass, FalseClass, Symbol, String, Array, Hash, Comparable, Enumerable, Kernel, Object,
  BasicObject, Animal, Walks, Swims, Duck, Bare, Liar, Class, Module, Animal.singleton_class, single.singleton_class, StandardError, Oops, Exception, Method, IO]
2.times do |round|
  objects.each do |name, object|
    yes = modules.select { |mod| both(object, mod).tap { |a, b| puts "#{name} #{mod}: #{a} #{b}" if a != b }.first }
    puts "#{name}: #{yes.map { |mod| mod.singleton_class? ? "singleton" : mod }.join(" ")}" if round == 0
    raise name.to_s unless yes == modules.select { |mod| mod === object }
  end
end

puts "-- modules added after the first call"
duck, animal = Duck.new, Animal.new
late = Module.new
puts [both(duck, Swims), both(duck, late), both(1, Swims), both(nil, late)].inspect
Animal.include(Swims)
puts [both(duck, Swims), both(animal, Swims)].inspect
Duck.prepend(late)
puts [both(duck, late), both(animal, late)].inspect
animal.extend(late)
puts [both(animal, late), both(Animal.new, late)].inspect
Integer.include(Swims)
NilClass.include(late)
puts [both(1, Swims), both(nil, late), both(2**70, Swims), both(:a, Swims)].inspect
Animal.extend(Swims)
puts [both(Animal, Swims), both(Duck, Swims), both(Walks, Swims)].inspect

puts "-- arguments that are no modules"
[1, nil, "String", :String, Object.new, [String], BasicObject.new].each_with_index do |bad, i|
  show("bad #{i}") { isa(Animal.new, bad) }
  show("bad #{i} kind_of?") { kind(1, bad) }
end
show(:none) { 1.is_a?() }
show(:two) { 1.is_a?(Integer, 2) }
show(:two_kind) { 1.kind_of?(Integer, 2) }
show(:splat) { 1.is_a?(*[Integer]) }
show(:splat_two) { 1.is_a?(*[Integer, 2]) }
show(:keywords) { 1.is_a?(a: 1) }
show(:no_keywords) { 1.is_a?(Integer, **{}) }
show(:with_block) { 1.is_a?(Integer) { raise "never" } }
show(:block_argument) { 1.kind_of?(Integer, &:never) }
show(:safe) { [1&.is_a?(Integer), nil&.is_a?(Integer)] }
def deep(object, mod) = object.is_a?(mod)
begin
  deep(1, 2)
rescue TypeError => error
  puts error.backtrace.map { |line| line[/in .*/] }.first(2).inspect
end

puts "-- other ways to it"
show(:send) { [1.send(:is_a?, Integer), 1.public_send(:kind_of?, String), 1.__send__(:is_a?, 2)] }
show(:method) { m = 1.method(:is_a?); [m.call(Integer), m.unbind.bind_call("a", String), m.owner, m.arity, m.name] }
show(:kind_of_method) { m = 1.method(:kind_of?); [m.call(Integer), m.owner, m.arity, m.name, m.original_name] }
show(:block) { [1, "a", nil].map { |x| [x.is_a?(Integer), x.kind_of?(String)] } }
show(:to_proc) { [Integer, String].map(&1.method(:is_a?)) }
show(:symbol) { [[1, Integer], ["a", Integer]].map { |x, mod| [x].inject { } || x.then { |y| y.is_a?(mod) } } }
show(:nested) { !1.is_a?(Integer) || (1.is_a?(Integer) && !nil.is_a?(Integer)) }
show(:bare) { isa(BasicObject.new, BasicObject) }
show(:defined) { [defined?(1.is_a?), defined?(BasicObject.new.is_a?)] }

puts "-- of its own"
class ByDef; def is_a?(mod) = mod == :mine || super; end
class ByKind; def kind_of?(mod) = mod == :mine || super; end
module Answers; def is_a?(mod) = mod == :mine ? :yes : super; def kind_of?(mod) = mod == :mine ? :kind : super; end
class ByInclude; include Answers; end
class ByPrepend; prepend Answers; end
class SubDef < ByDef; end
class ByMissing; undef_method :is_a?; def method_missing(name, *args) = [name, *args]; def respond_to_missing?(*) = true; end
class Quiet; private :is_a?; def ask = [is_a?(Quiet), (self.is_a?(String))]; end
class Guarded; protected :kind_of?; def ask(other) = other.kind_of?(Guarded); end
[ByDef, ByKind, ByInclude, ByPrepend, SubDef].each do |klass|
  [:mine, klass, String, 1].each { |mod| show("#{klass} #{mod}") { isa(klass.new, mod) }; show("#{klass} #{mod} kind_of?") { kind(klass.new, mod) } }
end
show(:missing) { both(ByMissing.new, ByMissing) }
2.times { show(:quiet) { isa(Quiet.new, Quiet) } }
show(:quiet_kind) { kind(Quiet.new, Quiet) }
show(:quiet_inside) { Quiet.new.ask }
show(:guarded) { kind(Guarded.new, Guarded) }
show(:guarded_inside) { Guarded.new.ask(Guarded.new) }
class Plain; end
plain = Plain.new
puts [both(plain, Plain), both(plain, String)].inspect
def plain.is_a?(mod) = :single
puts [both(plain, Plain), both(Plain.new, Plain)].inspect
plain.singleton_class.remove_method(:is_a?)
puts both(plain, Plain).inspect
plain.extend(Answers)
puts [both(plain, Plain), both(plain, String), kind(Plain.new, Plain)].inspect
class Plain; def is_a?(mod) = :reopened; end
puts both(Plain.new, Plain).inspect
class Plain; remove_method :is_a?; end
puts both(Plain.new, Plain).inspect
class Integer; def is_a?(mod) = :integer; end
puts [both(1, Integer), both(2**70, Integer), both(1.5, Float), both("a", String)].inspect
class Integer; remove_method :is_a?; end
puts both(1, Integer).inspect

puts "-- delegators"
require "delegate"
class Wrapped < SimpleDelegator; end
class Typed < DelegateClass(Array); end
[SimpleDelegator.new("a"), Wrapped.new([1]), Typed.new([1])].each do |object|
  puts [String, Array, Delegator, SimpleDelegator, Wrapped, Typed, Kernel, Object, BasicObject].select { |mod| both(object, mod) == [true, true] }.inspect
end

puts "-- refined"
module Refined
  refine(Object) { def is_a?(other) = other == :mine ? :refined : super }
  refine(Integer) { def kind_of?(other) = :number }
end
module Within
  using Refined
  def self.isa(object, mod) = object.is_a?(mod)
  def self.kind(object, mod) = object.kind_of?(mod)
end
2.times { show(:refined) { [Within.isa("a", :mine), Within.isa("a", String), Within.isa(1, :mine), Within.kind(1, 2), Within.kind("a", String), both("a", String), both(1, String)] } }

puts "-- traced"
def traced(name)
  seen = []
  TracePoint.new(:call) { |tp| seen << tp.method_id if %i[is_a? kind_of?].include?(tp.method_id) }.enable { yield }
  puts "#{name}: #{seen.inspect}"
end
traced(:plain) { both("a", String) }
traced(:own) { both(ByInclude.new, String) }

puts "-- replaced"
$asked = 0
module Kernel
  alias plain_is_a? is_a?
  def is_a?(mod)
    $asked += 1
    plain_is_a?(mod)
  end
end
def asked
  $asked = 0
  answers = yield
  [answers, $asked]
end
puts asked { [isa("a", String), isa(1, String), isa(nil, NilClass)] }.inspect
puts asked { [kind("a", String), kind(1, String)] }.inspect
module Kernel; alias is_a? plain_is_a?; end
puts asked { [both("a", String), both(1, String), both(nil, NilClass)] }.inspect
class Object; def kind_of?(mod) = :object; end
puts [both("a", String), both(1, String), both(plain, Plain)].inspect
class Object; remove_method :kind_of?; end
puts [both("a", String), both(1, String), both(plain, Plain)].inspect

puts "-- in Ractors"
Warning[:experimental] = false
puts 3.times.map { |i| Ractor.new(i) { |n| 50.times.map { |k| [n, "a", :b, nil, Duck.new][k % 5] }.map { |x| [x.is_a?(Integer), x.is_a?(Walks), x.kind_of?(NilClass)] }.tally } }.map(&:value).uniq.inspect
