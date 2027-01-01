# The same in Ractors, of a list they share and of their own.
SHARED = Ractor.make_shareable([[2.5, 1e300, -1.5], %w[b a é], %i[b a c], [2**70, 1, 2**69], [[2, "b"], [2, "a"]]])
got = 3.times.map do |n|
  Ractor.new(n) do |n|
    SHARED.map { |list| [list.sort, list.min, list.max(2), list.sort_by { |x| x }] } <<
      [n + 0.5, 2**70, n].sort << ["b#{n}", "a#{n}"].minmax
  end
end
got.each { |r| p r.value }
