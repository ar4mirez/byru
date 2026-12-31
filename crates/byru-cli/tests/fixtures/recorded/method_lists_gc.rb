# The method lists, and `is_a?`, with a collection at every allocation (#131).
module Extra; def extra; end; private def quiet; end; end
class One; def a; end; protected def b; end; private def c; end; undef_method def d; end; end
class Two < One; include Extra; public :c; def self.e; end; end
object = Two.new
def object.f; end
object.extend(Module.new { def g; end })
plain = Object.new
want = nil
GC.stress = true
4.times do
  got = [
    Two.instance_methods(false), Two.public_instance_methods - Object.public_instance_methods,
    Two.protected_instance_methods, One.private_instance_methods(false), One.undefined_instance_methods,
    object.methods - plain.methods, object.singleton_methods, object.public_methods(false), Two.singleton_methods,
  ].map(&:sort)
  got << [object, plain, Two, Extra, 1, nil, :a, "s"].map { |x| [One, Extra, Class, Module, Kernel, Integer].map { |mod| [x.is_a?(mod), x.kind_of?(mod)] } }
  got << (begin; object.is_a?(3); rescue TypeError => error; error.message; end)
  want ||= got
  raise "changed" unless got == want
end
GC.stress = false
want.each { |list| puts list.inspect }
