# A program's own `<=>` on the core classes is asked by min_by and the others,
# as receiver and argument, and how often.
ask = lambda do |what, &body|
  $heard = []
  $on = true
  begin
    got = body.()
  ensure
    $on = false
  end
  puts "#{what}: #{got.inspect} #{$heard.size} #{$heard.first(6).inspect}"
end
[Integer, Float, String].each do |klass|
  old = klass.instance_method(:<=>)
  list = { Integer => [3, 1, 2, 1, 5], Float => [3.5, 1.5, 2.5, 1.5, 0.5], String => %w[c a b a d] }[klass]
  klass.define_method(:<=>) do |other|
    if $on
      $on = false
      $heard << [self, other]
      $on = true
    end
    old.bind_call(self, other)
  end
  ask.("#{klass} min_by") { list.min_by { |x| x } }
  ask.("#{klass} max_by") { list.max_by { |x| x } }
  ask.("#{klass} minmax_by") { list.minmax_by { |x| x } }
  ask.("#{klass} min_by(2)") { list.min_by(2) { |x| x } }
  ask.("#{klass} max_by(2)") { list.max_by(2) { |x| x } }
  ask.("#{klass} min(2)") { list.min(2) }
  ask.("#{klass} max(1)") { list.max(1) }
  ask.("#{klass} max(9)") { list.max(9) }
  ask.("#{klass} min{}") { list.min { |a, b| b <=> a } }
  ask.("#{klass} minmax{}") { list.minmax { |a, b| b <=> a } }
  klass.define_method(:<=>, old)
end
class Loud < String
  def <=>(other) = (puts("#{self}~#{other}"); super)
end
p [Loud.new("b"), "a", Loud.new("c")].min_by { |x| x }
p [Loud.new("b"), "a", Loud.new("c")].max(2)
quiet = "b".dup
def quiet.<=>(other) = (puts("quiet~#{other}"); -1)
p ["a", quiet, "c"].min_by { |x| x }
p ["a", quiet, "c"].min_by(1) { |x| x }
