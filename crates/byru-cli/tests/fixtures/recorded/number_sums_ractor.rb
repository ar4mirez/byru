# The same in Ractors, of a list they share and of their own.
SHARED = Ractor.make_shareable([[1, 2, 3], [0.1, 0.2, 0.3, 1e300, -1e300], [2**70, 1, -2**70], [1, 2.5, 1/3r], [2**62 - 1, 1, 0.5]])
got = 3.times.map do |n|
  Ractor.new(n) do |n|
    SHARED.map { |list| [list.sum, list.sum(0.1), list.sum { |x| x * n }, list.inject(:+), list.reduce(n, :*)] } <<
      [n + 0.5, 2**70, n].sum << (0..n).sum { |x| x / 10.0 }
  end
end
got.each { |r| p r.value }
