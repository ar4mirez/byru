# A finalizer does not run inside a method of the core library, which is Ruby
# here: a Hash or an Array the program is changing is whole to it, as CRuby's C
# methods are (#130). Each round's dead object deletes its own key from a Hash
# while the program stores and deletes others; what a finalizer deletes inside
# `Hash#delete`, which builds the pairs it keeps anew, came back.
class Forget
  def initialize(table, key)
    @table = table
    @key = key
  end

  def call(_id)
    @table.delete(@key)
    $ran += 1
  end
end

def dead(table, key)
  table[key] = 0
  ObjectSpace.define_finalizer(Object.new, Forget.new(table, key))
  nil
end

$ran = 0
table = {}
lost = 0
1.upto(ROUNDS = 1500) do |i|
  dead(table, -i)
  table[i] = [i]
  lost += 1 unless table.key?(i)
  table.delete(i)
  lost += 1 if table.key?(i)
end
during = $ran
2.times { GC.start }
puts "finalizers ran during the rounds: #{during > 0}, and by the end: #{$ran == ROUNDS}"
puts "stores or deletes lost: #{lost}, keys of dead objects left: #{table.size}"
