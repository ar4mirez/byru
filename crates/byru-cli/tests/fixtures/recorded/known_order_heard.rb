# A program's own `<=>` is asked, whenever it was written, and by whom.
def heard
  $heard = []
  $on = true
  got = begin
    yield
  rescue => e
    "#{e.class}: #{e.message}"
  end
  $on = false
  "#{got.inspect} #{$heard.size} #{$heard.first(8).inspect}"
end

LISTS = { Integer => [3, 1, 2, 1, 5], Float => [3.5, 1.5, 2.5, 1.5, 0.5], String => %w[c a b a d], Symbol => %i[c a b a d],
          Array => [[3], [1], [2], [1], [5]] }
MIXED = [3, 1.5, 2**70, 0.5]
PAIRS = [[1, 2.5], [1, 1.5], [0, :a]]

def ask(name, list)
  puts "#{name} sort: #{heard { list.sort }}", "#{name} sort!: #{heard { list.dup.sort! }}"
  puts "#{name} min: #{heard { list.min }}", "#{name} max: #{heard { list.max }}", "#{name} minmax: #{heard { list.minmax }}"
  puts "#{name} min(2): #{heard { list.min(2) }}", "#{name} max(9): #{heard { list.max(9) }}"
  # How often sort_by asks is the sort's own affair.
  puts "#{name} sort_by: #{heard { list.sort_by { |x| x } }[/.*?\]+(?= \d)/]} #{$heard.empty?}"
end

def note(a, b)
  return unless $on
  $on = false
  $heard << [a, b]
  $on = true
end

LISTS.each { |klass, list| ask("#{klass} before", list) }
LISTS.each do |klass, list|
  old = klass.instance_method(:<=>)
  klass.define_method(:<=>) { |other| note(self, other); old.bind_call(self, other) }
  ask("#{klass} redefined", list)
  ask("mixed, #{klass} redefined", MIXED)
  ask("pairs, #{klass} redefined", PAIRS)
  klass.define_method(:<=>, old)
  p list.sort, list.min, list.max(2), MIXED.minmax
end

# A prepended module, and one in Comparable, which these classes do not ask.
module Turned
  def <=>(other) = $turned ? -super : super
end
module Comparable
  def <=>(other) = raise("asked")
end
LISTS.each_value { |list| p list.sort, list.max }
[Float, Symbol].each do |klass|
  klass.prepend(Turned)
  $turned = true
  p LISTS[klass].sort, LISTS[klass].min, LISTS[klass].max(2), LISTS[klass].minmax, LISTS[klass].sort_by { |x| x }
  $turned = false
  p LISTS[klass].sort
end
# A Symbol is compared by its name, not by what its `to_s` answers.
class Symbol
  def to_s = "same"
end
p %i[c a b].sort == %i[a b c], %i[c a b].min == :a, :a <=> :b
