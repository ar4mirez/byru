# `Module#===` in every place, collecting at every allocation, over objects
# and classes nothing else holds (#131).
GC.stress = true
def kinds(x)
  case x
  when Comparable then [:comparable, x.to_s]
  when Array then [:array, x.map(&:to_s)]
  when Class then [:class, x.name]
  when Exception then [:error, x.message]
  else [:other, x.class.name]
  end
end
3.times do |i|
  p kinds("a#{i}"), kinds(["b#{i}", i]), kinds(Class.new), kinds(RuntimeError.new("c#{i}")), kinds({ i => "d" })
  p Class.new === Class.new.new, (klass = Class.new) === klass.new, Module.new === "x#{i}"
  p begin
    raise ArgumentError, "e#{i}"
  rescue Class.new(StandardError), Class.new(IOError) => error
    [:wrong, error]
  rescue ArgumentError, IOError => error
    [error.message, String === error.message, error.class === error]
  end
  extended = "f#{i}".dup.extend(mod = Module.new)
  p [mod === extended, String === extended, (case extended; when mod then extended + "!"; end)]
  p ["g#{i}", i, nil].grep(String), ["h#{i}", i].map(&Integer.method(:===))
end
