# Which of Integer's methods a program can redefine and have a Range ask.
$asked = Hash.new(0)
$on = false
was = {}
%i[+ - * / < <= > >= == === <=> succ coerce size].each do |name|
  next unless Integer.method_defined?(name)
  was[name] = Integer.instance_method(name)
end
results = []
%i[- * / < <= >= == <=> succ coerce size +].each do |name|
  next unless was[name]
  old = was[name]
  count = 0
  on = false
  Integer.define_method(name) do |*given|
    if on
      on = false
      count = count.next
      on = true
    end
    old.bind_call(self, *given)
  end
  ask = lambda do |what, &body|
    count = 0
    on = true
    begin
      body.call
    ensure
      on = false
    end
    results << "#{what} #{name} #{count}" 
  end
  r, e, big = (1..3), (1...3), (2**64..2**64 + 2)
  ask.("each") { r.each { } }
  ask.("each excl") { e.each { } }
  ask.("each big") { big.each { } }
  ask.("each across") { (2**62 - 1..2**62 + 1).each { } }
  ask.("each endless") { (1..).each { break } }
  ask.("reverse_each") { r.reverse_each { } }
  ask.("reverse_each big") { big.reverse_each { } }
  ask.("to_a") { r.to_a }
  ask.("sum") { r.sum }
  ask.("sum big") { big.sum(1) }
  ask.("count") { r.count }
  ask.("include?") { r.include?(2) }
  ask.("cover?") { r.cover?(2) }
  ask.("===") { e === 3 }
  ask.("map") { r.map { } }
  ask.("float end") { (1..3.5).each { } }
  ask.("inject") { r.inject(:+) }
  Integer.define_method(name, old)
end
puts results

class Range
  alias plain each
  def each = block_given? ? plain { |x| yield x * 10 } : plain
end
p (1..3).to_a, (1..3).sum, (1..3).map { |x| x }, (1..3).sum { |x| x }, (1..3).entries, (1..3).first(2), (1..3).inject(:+)
