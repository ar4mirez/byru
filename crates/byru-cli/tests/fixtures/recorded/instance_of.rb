# `instance_of?` for every kind of object and module, at one site, and with
# every way a program has to put a method of its own in the way, before and
# after the site has run (#131).
def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message}"
  end
  puts "#{name}: #{answer.inspect}"
end

def own(object, mod) = object.instance_of?(mod)

module Walks; end
module Early; end
class Animal; include Walks; end
class Duck < Animal; end
class Ahead; prepend Early; end
class Bare < BasicObject; include ::Kernel; end
class Liar; def class = String; def ==(_) = true; def equal?(_) = true; end
class Oops < StandardError; end
class SubModule < Module; end
single = Animal.new
def single.quack = 1
extended = Animal.new.extend(Early)
objects = {
  int: 1, big: 2**70, float: 1.5, odd_float: 1e300, nan: Float::NAN, nil: nil, true: true, false: false, sym: :a, dsym: "a b".to_sym,
  str: "s", ary: [], hash: {}, range: 1..2, regexp: /a/, proc: -> {}, rational: 1r, complex: 1i,
  animal: Animal.new, duck: Duck.new, ahead: Ahead.new, bare: Bare.new, liar: Liar.new, single: single, extended: extended, frozen: Animal.new.freeze,
  klass: Animal, mod: Walks, sub_module: SubModule.new, meta: Animal.singleton_class, struct: Struct.new(:a).new(1), oops: Oops.new,
  method: 1.method(:+), main: self, enum: [1].each, thread: Thread.current, io: $stdout, time: Time.at(0), binding: binding,
}
modules = [Integer, Numeric, Float, NilClass, TrueClass, FalseClass, Symbol, String, Array, Hash, Comparable, Enumerable, Kernel, Object,
  BasicObject, Animal, Walks, Early, Ahead, Duck, Bare, Liar, Class, Module, SubModule, Animal.singleton_class, single.singleton_class,
  extended.singleton_class, StandardError, Oops, Exception, Method, IO, Range, Proc, Thread, Time, Binding, Rational]
2.times do |round|
  objects.each do |name, object|
    yes = modules.select { |mod| own(object, mod) }
    puts "#{name}: #{yes.map { |mod| mod.singleton_class? ? "singleton" : mod }.join(" ")}" if round == 0
    raise name.to_s unless yes == modules.select { |mod| object.instance_of?(mod) } && yes.size < 2
  end
end

puts "-- one receiver at a site, then others"
def strings(object) = object.instance_of?(String)
puts [strings("a"), strings("b"), strings(:a), strings(nil), strings(Class.new(String).new), strings(Liar.new), strings("c")].inspect
puts (1..3).map { |i| eval("[i.instance_of?(Integer), 'a'.instance_of?(Integer), nil.instance_of?(NilClass), single.instance_of?(Animal)]") }.uniq.inspect

puts "-- arguments that are no modules"
[1, nil, "String", :String, Object.new, [String]].each_with_index do |bad, i|
  2.times { show("bad #{i}") { own(Animal.new, bad) } }
  show("bad #{i} cold") { eval("1.instance_of?(bad)") }
end
show(:bare_argument) { own(1, BasicObject.new) }
show(:none) { 1.instance_of?() }
show(:two) { 1.instance_of?(Integer, 2) }
show(:splat) { 1.instance_of?(*[Integer]) }
show(:splat_two) { 1.instance_of?(*[Integer, 2]) }
show(:keywords) { 1.instance_of?(a: 1) }
show(:no_keywords) { 1.instance_of?(Integer, **{}) }
show(:with_block) { 1.instance_of?(Integer) { raise "never" } }
show(:block_argument) { 1.instance_of?(Integer, &:never) }
show(:safe) { [1&.instance_of?(Integer), nil&.instance_of?(Integer)] }
show(:send) { [1.send(:instance_of?, Integer), 1.public_send(:instance_of?, String), 1.method(:instance_of?).call(Integer), [1, "a"].map { |x| x.instance_of?(Integer) }] }
show(:unbound) { Kernel.instance_method(:instance_of?).bind_call(Liar.new, Liar) }
show(:outside) { BasicObject.new.instance_of?(BasicObject) }
show(:lying_module) { m = Module.new { def self.class = Integer; def self.ancestors = raise }; [own(1, m), own(1, Class.new { def self.class = Integer })] }

puts "-- a program's own"
def asks(object) = object.instance_of?(Animal)
animal, duck = Animal.new, Duck.new
puts [asks(animal), asks(duck), asks(1)].inspect
class Duck; def instance_of?(mod) = [:duck, super]; end
puts [asks(animal), asks(duck), asks(1)].inspect
def animal.instance_of?(mod) = [:single, super]
puts [asks(animal), asks(Animal.new)].inspect
module Ahead2; def instance_of?(mod) = [:ahead, super]; end
Integer.prepend(Ahead2)
puts [asks(1), asks("a"), asks(1.5)].inspect
module Refined
  refine(String) { def instance_of?(mod) = [:refined, super] }
end
module Refining
  using Refined
  def self.asks(object) = object.instance_of?(Animal)
end
puts [Refining.asks(1.5), Refining.asks("a"), Refining.asks(Animal.new), asks("a")].inspect
class Hidden; private def instance_of?(mod) = :hidden; end
class Private; private :instance_of?; def own_call(mod) = instance_of?(mod); end
class Without; undef_method :instance_of?; end
2.times do
  show(:hidden) { asks(Hidden.new) }
  show(:private) { asks(Private.new) }
  show(:private_self) { Private.new.own_call(Private) }
  show(:without) { asks(Without.new) }
  show(:after) { asks(Animal.new) }
end
class Aliased; alias of? instance_of?; end
show(:aliased) { [Aliased.new.of?(Aliased), Aliased.new.of?(Object)] }
puts Ractor.new { [1.5.instance_of?(Float), "a".instance_of?(Symbol), :a.instance_of?(Symbol)] }.value.inspect
module Kernel
  alias_method :first_instance_of?, :instance_of?
  def instance_of?(mod) = [:kernel, first_instance_of?(mod)]
end
puts [asks(Animal.new), asks(1), asks(nil), own(:a, Symbol)].inspect
