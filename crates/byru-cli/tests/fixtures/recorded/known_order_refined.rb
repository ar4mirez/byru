# A refinement of `<=>` is its file's own: a sort in the core library does not see it.
module Backwards
  [Integer, Float, String, Symbol, Array].each do |klass|
    refine(klass) { def <=>(other) = -super }
  end
end
using Backwards
p 1 <=> 2, 1.5 <=> 2.5, "a" <=> "b", :a <=> :b, [1] <=> [2], [1.5] <=> [1.5]
[[2, 1, 3], [2.5, 1.5], %w[b a], %i[b a], [[2], [1]], [2, 1.5]].each do |list|
  p list.sort, list.min, list.max, list.minmax, list.min(1), list.sort_by { |x| x }, list.sort { |a, b| a <=> b }
end
