# The lists of a class's and an object's methods: which names are in each,
# whatever hides, moves or narrows a method. The order of the names is the
# implementation's own, so each list is sorted here (#131).
LISTS = %i[instance_methods public_instance_methods protected_instance_methods private_instance_methods]
OBJECT_LISTS = %i[methods public_methods protected_methods private_methods singleton_methods]

# What `list` names that a plain object's has not, each name once.
def shown(list, plain = [])
  raise "a name twice: #{list.tally.select { |_, n| n > 1 }}" unless list.uniq.size == list.size
  (list - plain).sort.inspect
end

def lists(name, mod)
  puts "#{name}:"
  LISTS.each do |list|
    base = Class === mod ? Object : Module.new
    puts "  #{list}: #{shown(mod.__send__(list), base.__send__(list))} own #{shown(mod.__send__(list, false))}"
  end
  puts "  undefined: #{shown(mod.undefined_instance_methods)}"
end

def of_object(name, object)
  puts "#{name}:"
  plain = Module === object ? Class.new : Object.new
  OBJECT_LISTS.each do |list|
    puts "  #{list}: #{shown(object.__send__(list), plain.__send__(list))}"
  end
  puts "  own: #{shown(object.methods(false))} #{shown(object.singleton_methods(false))} #{shown(object.protected_methods(false))}"
end

class Base
  def shown_one; end
  def shown_two; end
  def narrowed; end
  def gone; end
  def taken; end
  def again; end
  attr_reader :read
  attr_writer :written
  attr_accessor :both
  define_method(:made) {}
  define_method(:"with space") {}
  def ask?; end
  def bang!; end
  def set=(value); end
  def +(other); end
  def [](index); end
  def été; end
  def 名前; end
  def __mine; end
  def __asks__?; end
  attr_accessor :__set
  def initialize; end
  protected def guarded; end
  protected def opened; end
  private def hidden; end
  private def raised; end
  alias other shown_one
  alias_method :hidden_other, :hidden
end

class Sub < Base
  private :narrowed
  public :raised, :opened
  protected :shown_two
  undef gone
  remove_method(:taken) rescue puts "#{$!.class}: #{$!.message}"
  def again; end
  def again; end
  def late; end
  undef_method :late
end

class Under < Sub
  def gone; end
  public :narrowed
  def self.of_class; end
end

lists(:Base, Base)
lists(:Sub, Sub)
lists(:Under, Under)
Base.class_eval { remove_method :taken; undef_method :again }
lists(:"Base, changed", Base)
lists(:"Under, changed", Under)

puts "-- modules"
module Helps
  def help; end
  def shown_one; end
  private def helps_quietly; end
  module_function def both_ways; end
  module_function
  def also_both; end
end
module Leads
  def lead; end
  private def shown_two; end
  undef_method :lead
  def shown_last; end
end
module Inner
  def inner; end
end
class Mixed < Base
  include Helps
  prepend Leads
  def lead; end
  def help; end
end
lists(:Helps, Helps)
lists(:Mixed, Mixed)
Helps.include(Inner)
lists(:"Mixed, a module added to one", Mixed)
of_object(:Helps, Helps)

puts "-- refined"
module Refines
  refine(Base) do
    def refined; end
    def shown_one; end
    private def refined_quietly; end
  end
end
using Refines
lists(:"Base, refined", Base)
Refines.refinements.each { |refinement| puts shown(refinement.instance_methods(false)) }

puts "-- objects"
of_object(:plain, Base.new)
one = Under.new
def one.single; end
def one.shown_one; end
one.singleton_class.class_eval { private def single_quietly; end; protected def single_guarded; end }
of_object(:one, one)
module Near
  def near; end
  def both; end
  private def nearer_hides; end
  undef_method def nearer_gone; end
end
module Far
  def far; end
  def both; end
  def nearer_hides; end
  def nearer_gone; end
  private def far_quietly; end
end
one.extend(Far)
one.extend(Near)
of_object(:"one, extended", one)
one.singleton_class.prepend(Module.new { def in_front; end })
of_object(:"one, prepended", one)
of_object(:range, 1..2)
of_object(:symbol, :a)
of_object(:nil, nil)

puts "-- classes"
class Upper
  def self.made_here; end
  def self.closed; end
  def self.dropped; end
  class << self
    attr_accessor :setting
    protected def kept; end
    private def quiet; end
  end
end
class Lower < Upper
  extend Far
  class << self
    private :closed
    undef_method :dropped
    def lower; end
  end
end
of_object(:Upper, Upper)
of_object(:Lower, Lower)
puts shown(Lower.public_methods(false), Class.new.public_methods(false)), shown(Upper.public_methods(false), Class.new.public_methods(false))
puts shown(Lower.private_methods(false), Class.new.private_methods(false))
puts shown(Lower.singleton_class.instance_methods(false)), shown(Lower.singleton_class.singleton_class.instance_methods(false))
copy = Lower.clone
of_object(:"a copy", copy)
lists(:"a copy of Sub", Sub.dup)

puts "-- defined while a list is walked"
class Grows
  def a1; end
  def a2; end
  def self.method_added(name)
    (@added ||= []) << [name, instance_methods(false).include?(name), private_instance_methods(false).include?(name)]
  end
  class << self; attr_reader :added; end
  private
  def a3; end
end
Grows.public_instance_methods(false).each { |name| Grows.define_method(:"#{name}_more") {} }
Grows.instance_methods(false).each { |name| Grows.undef_method(name) if name.end_with?("more") }
lists(:Grows, Grows)
puts Grows.added.sort.inspect
list = Grows.instance_methods(false)
list << :mine
puts shown(Grows.instance_methods(false)), list.frozen?

puts "-- arguments"
puts shown(Sub.instance_methods(nil)), shown(Sub.instance_methods(1), Object.instance_methods)
begin
  Sub.instance_methods(1, 2)
rescue ArgumentError => error
  puts error.message
end
puts BasicObject.instance_methods.sort.inspect, BasicObject.public_instance_methods(false).sort.inspect
puts Module.new.instance_methods.inspect, Class.new(BasicObject).instance_methods(false).inspect

puts "-- names that spell alike in two encodings"
Two = Class.new { define_method("é") {}; define_method("é".encode("ISO-8859-1")) {}; define_method("\xff".b) {} }
puts Two.instance_methods(false).map { |name| [name.to_s.bytes, name.encoding.to_s] }.sort.inspect

puts "-- many"
Many = Class.new { 600.times { |i| define_method(:"m#{i}") {} } }
More = Class.new(Many) { 300.times { |i| private(:"m#{i}") }; 100.times { |i| undef_method(:"m#{i}") } }
puts [Many, More].map { |mod| LISTS.map { |list| (mod.__send__(list) - Object.__send__(list)).size } + [mod.undefined_instance_methods.size] }.inspect

puts "-- a program's own names for core methods"
class String
  alias __size_by_alias size
  alias_method :__size_by_alias_method, :size
  define_method(:__size_by_define_method, instance_method(:size))
end
class Object
  alias __puts_by_alias puts
  alias_method :__puts_by_alias_method, :puts
  define_method(:__puts_by_define_method, Kernel.instance_method(:puts))
  private :__puts_by_define_method
end
def own_names(list) = list.grep(/\A__(size|puts)_by_/).sort.inspect
[String, Object].each do |mod|
  puts "#{mod}: #{own_names(mod.instance_methods(false))} #{own_names(mod.private_instance_methods)} #{own_names(mod.private_instance_methods(false))}"
end
["text", Object.new].each { |object| puts "#{object.class}: #{own_names(object.methods)} #{own_names(object.private_methods)}" }

puts "-- a class with no allocator"
[Binding, Class.new(Binding) { def self.inspect = "not asked" }].each do |mod|
  puts [mod.public_methods(false), mod.methods].map { |list| list & %i[allocate new] }.inspect, mod.singleton_methods(false).inspect
  begin
    mod.allocate
  rescue TypeError => error
    puts error.message.sub(/0x\h+/, "0x")
  end
end

puts "-- in Ractors"
Warning[:experimental] = false
puts 3.times.map { Ractor.new { 20.times.map { [Sub.instance_methods(false).sort, Under.protected_instance_methods.sort, Lower.singleton_methods.sort] }.uniq } }.map(&:value).uniq.inspect
