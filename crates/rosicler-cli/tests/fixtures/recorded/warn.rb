# `Kernel#warn` is the engine's own with RubyGems loaded, private, with CRuby's
# parameters, and `uplevel:` counts the program's frames alone (#130).
$VERBOSE = false
$stderr = $stdout
p Gem::VERSION.class, Kernel.instance_method(:warn).parameters, Kernel.instance_method(:warn).source_location&.first&.start_with?("<internal:")
p Kernel.private_instance_methods.include?(:warn), Object.new.method(:warn).owner
def a = warn("x", uplevel: 0)
def b = warn("x", uplevel: 1)
a
b
[1].each { b }
[1].each { |x| warn("in", uplevel: 1) }
tap { warn "up", uplevel: 9 }
warn("x", "y", ["z"], category: nil)
begin; warn("x", category: :nope); rescue ArgumentError => e; p e.message; end
begin; warn("x", zork: 1); rescue ArgumentError => e; p e.message; end
begin; warn("x", uplevel: -1); rescue ArgumentError => e; p e.message; end
class Log; def method_missing(level, message = nil) = [level, message, block_given?]; def respond_to_missing?(*) = true; end
p Log.new.warn("w"), Log.new.info("i"), Log.new.warn { 1 }
