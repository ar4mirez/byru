# `Random.urandom` with a collection at every allocation.
GC.stress = true
kept = [0, 1, 16, 257, 70_000, 1_500_000].map { |size| Random.urandom(size) }
seeds = Array.new(3) { Random.new_seed }
GC.stress = false
p kept.map(&:bytesize), kept.map(&:encoding).uniq, seeds.uniq.size
p kept.last.bytes.tally.size
