# `allocate`, `new` and `dup` for classes that have an allocator and classes
# that have none, whatever a program does to their names (#131).
def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message.gsub(/0x\h+/, "0x")}"
  end
  puts "#{name}: #{answer.inspect.gsub(/0x\h+/, "0x")}"
end

class Plain; attr_reader :set; def initialize = @set = true; end
class MyBinding < Binding; end
class MyMethod < Method; end
class MyUnbound < UnboundMethod; end
class Deeper < MyMethod; def initialize(*) = nil; end
made = Class.new(Method)
binding_class, method_class, unbound_class = Binding, Method, UnboundMethod
refused = { Binding: Binding, Method: Method, UnboundMethod: UnboundMethod, MyBinding: MyBinding, MyMethod: MyMethod,
  MyUnbound: MyUnbound, Deeper: Deeper, anonymous: made, under: Class.new(made), copy: Method.dup, clone: MyUnbound.clone,
  named_later: Class.allocate.tap { |c| c.send(:initialize, UnboundMethod) } }
bound = Class.instance_method(:allocate)
2.times do |round|
  refused.each do |name, klass|
    show("#{name}.allocate") { klass.allocate }
    show("#{name}.allocate, cold") { eval("klass.allocate") } if round == 0
    show("#{name}.send") { klass.send(:allocate) }
    show("#{name} bound") { bound.bind_call(klass) } if round == 0
    show("#{name}.new") { klass.new } if round == 0 && klass <= Binding
    show("#{name}.allocate(1)") { klass.allocate(1) }
    show("#{name} has it") { [klass.respond_to?(:allocate), klass.respond_to?(:new), klass.method(:allocate).owner] } if round == 0
  end
  next if round == 1
  Object.send(:remove_const, :Binding)
  Object.send(:remove_const, :Method)
  Method = Plain
  Object.send(:remove_const, :UnboundMethod)
  UnboundMethod = Class.new
end
show(:replaced) { [Method.allocate.class, Method.new.set, UnboundMethod.allocate.class, Class.new(Method).allocate.set] }
{ Binding: binding_class, Method: method_class, UnboundMethod: unbound_class }.each do |name, klass|
  Object.send(:remove_const, name) if Object.const_defined?(name)
  Object.const_set(name, klass)
end
show(:still) { [binding.class.equal?(binding_class), 1.method(:+).class.equal?(method_class), Integer.instance_method(:+).class.equal?(unbound_class)] }

puts "-- what has one"
list = [Object, BasicObject, Plain, Class.new, Class.new(Plain), String, Array, Hash, Class.new(String), Class.new(Array), Class.new(Hash),
  Exception, StandardError, KeyError, Class.new(StandardError), Range, Struct.new(:a), Regexp, Comparable.class, Class, Time, Mutex, Queue, Random]
2.times do |round|
  list.each_with_index do |klass, i|
    show("#{i} #{klass.name}") do
      object = klass.allocate
      [Kernel.instance_method(:class).bind_call(object).equal?(klass), klass.respond_to?(:allocate)]
    end
  end
end
show(:fields) { [Plain.allocate.set, Plain.new.set, Plain.allocate.instance_variables, Struct.new(:a).allocate.a] }
show(:args) { Plain.allocate(1) }
show(:keywords) { Plain.allocate(a: 1) }
show(:singleton) { Plain.singleton_class.allocate }
show(:object_singleton) { Plain.new.singleton_class.allocate }
show(:uninitialized) { Class.allocate.allocate }
[Integer, Float, Symbol, NilClass, TrueClass, Proc].each { |klass| show("#{klass} none") { klass.allocate } unless klass == Integer || klass == NilClass || klass == TrueClass }

puts "-- a program's own"
class Own; def self.allocate = :own; def initialize = @a = 1; end
show(:own) { [Own.allocate, Own.new.class, Class.instance_method(:allocate).bind_call(Own).class] }
class OwnMethod < method_class; def self.allocate = :mine; end
show(:own_method) { [OwnMethod.allocate, (Class.instance_method(:allocate).bind_call(OwnMethod) rescue $!.class)] }
class Gone; class << self; undef_method :allocate; end; end
show(:gone) { Gone.allocate }
show(:gone_new) { [Gone.new.class, Gone.respond_to?(:allocate)] }

puts "-- copies"
show(:dup) { [Plain.new.dup.set, "a".dup, [1].dup, { a: 1 }.dup, Struct.new(:a).new(1).dup.a] }
show(:method_dup) { [1.method(:+).dup.call(2), 1.method(:+).clone.call(2), 1.method(:+).unbind.clone.name] }
show(:binding_dup) { [binding.dup.class.equal?(binding_class), binding.clone.local_variables.size > 3] }
show(:marshal) { Marshal.load(Marshal.dump([Plain.new, KeyError.new("x"), { a: "b" }])).map(&:class) }
