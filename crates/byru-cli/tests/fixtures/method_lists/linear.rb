# A hundred and twenty thousand methods, listed every way there is; and the order of a list:
# each module's names by their text, the nearest module's first.
names = Array.new(120_000) { |i| :"m#{i}" }
sorted = names.sort
wide = Class.new { names.each { |name| define_method(name) {} } }
below = Class.new(wide) { def b; end; def a; end; private :m7 }
object = Object.new
names.each { |name| object.define_singleton_method(name) {} }
object.extend(Module.new { def z; end; def y; end })

rest = Object.instance_methods
5.times do
  raise "own" unless wide.instance_methods(false) == sorted && wide.public_instance_methods(false) == sorted
  raise "empty" unless wide.protected_instance_methods(false).empty? && wide.private_instance_methods(false).empty?
  raise "inherited" unless below.public_instance_methods - rest == [:a, :b] + (sorted - [:m7])
  raise "narrowed" unless below.private_instance_methods.first == :m7 && !below.protected_instance_methods.include?(:m7)
  raise "object" unless object.methods - rest == sorted + [:y, :z]
  raise "singleton" unless object.singleton_methods == sorted + [:y, :z] && object.public_methods(false).first(120_002) == sorted + [:y, :z]
end
puts "listed"
