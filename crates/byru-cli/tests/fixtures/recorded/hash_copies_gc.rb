# The same with a collection at every allocation: what a copy, a merge, a
# comparison and a filter make is held by nothing else until they answer (#131).
class Own; attr_reader :id; def initialize(id) = @id = id; def hash = @id % 5; def eql?(o) = @id == o.id; def ==(o) = o.is_a?(Own) && @id == o.id; def inspect = "own#{@id}"; end
def fresh(from, to) = (from..to).each_with_object({}) { |i, h| h["key #{i}"] = "value #{i}"; h[:"sym#{i}"] = [i, "in #{i}"]; h[Own.new(i)] = Own.new(i); h[i * 1.5] = i % 3 == 0 ? nil : i.to_s }
def see(name, hash)
  GC.start
  seen = hash.to_a.map { |k, v| [k.is_a?(Own) ? "own#{k.id}" : k, v.is_a?(Own) ? "own#{v.id}" : v] }
  puts "#{name} #{hash.size} #{seen.flatten.join(",")}"
  puts hash.keys.all? { |key| hash.key?(key) }
end
base = fresh(1, 6)
[fresh(1, 2), fresh(1, 6), fresh(1, 2).compare_by_identity].each do |hash|
  more = hash.compare_by_identity? ? [8, 9] : [2, 3]
  GC.stress = true
  made = {
    dup: hash.dup, clone: hash.clone, compact: hash.compact, merge: hash.merge(fresh(*more)), block: hash.merge(fresh(*more)) { |_, a, b| [a, b].to_s },
    into: {}.merge(hash), from: Hash[hash], select: hash.select { |_, v| v.to_s.size > 4 }, reject: hash.reject { |_, v| v.to_s.size > 4 },
    tv: hash.transform_values { |v| "new #{v.class}" }, tk: hash.transform_keys { |k| "new #{k.hash % 1000 * 0}#{k.class}" }, to_h: hash.to_h { |k, v| [v.class.to_s, [k.class]] },
    delete_if: hash.dup.delete_if { |_, v| v.to_s.size > 4 }, keep_if: fresh(1, 2).keep_if { |_, v| v }, compact!: fresh(1, 3).compact!, literal: { first: "first", **hash }
  }
  columns = [hash.keys.size, hash.values.compact.size, hash.to_a.flatten(1).size]
  same = [hash == hash.dup, hash.eql?(hash.clone), base == fresh(1, 6), base.eql?(fresh(1, 6)), base == fresh(1, 7)]
  GC.stress = false
  made.each { |name, copy| see(name, copy) }
  puts columns.inspect, same.inspect
end
big = 12_000.times.to_h { |i| [i, "v#{i}"] }
copies = 5.times.map { |i| GC.start if i.odd?; [big.dup, big.to_a, big.merge({ a: "a" }), big.select { |k, _| k.even? }] }
puts copies.map { |a, b, c, d| [a == big, b.size, b.last, c.size, c[11_999], d.size] }.inspect
