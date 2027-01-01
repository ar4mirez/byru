# A refinement of `+` is its file's own: neither sum nor inject sees it.
p [1, 2].sum, [1.5, 2].inject(:+)
module Refined
  [Integer, Float].each do |klass|
    refine(klass) do
      def +(other) = [:refined, other]
      def *(other) = [:refined, other]
    end
  end
end
using Refined
p 1 + 2, 1.5 + 2
[[1, 2, 3], [1.5, 2.5], [1, 2.5], [2**70, 1]].each do |list|
  p list.sum, list.sum { |x| x }, list.sum(0.5), list.inject(:+), list.reduce(:*), list.inject("+"), list.inject(1, :+)
  p list.each_entry.sum, list.each_entry.inject(:+), list.first(2).inject { |a, b| a + b }
end
