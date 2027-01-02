# A Hash whose pairs come and go while every allocation collects.
def run(n)
  GC.stress = true
  h = {}
  (0...n).each { |i| h["k#{i}"] = "v#{i}" }
  (0...n).step(3) { |i| h.delete("k#{i}") }
  h["k0"] = "again"
  shifted = h.shift
  pairs = []
  h.each { |pair| pairs << pair }
  h.delete_if { |k, v| v.end_with?("4") }
  copy = h.merge({"m" => "m#{n}"}) { |_, a, b| a + b }
  wide = {"a#{n}" => "b#{n}", **h.transform_keys(&:to_sym), "c#{n}" => ["d#{n}"]}
  [h.size, shifted, pairs.last, h["k1"], h["k4"], copy.size, copy["m"], wide.size, wide[:k2], wide.keys.last, wide.values.last,
   h.to_a.flatten.join.sum, h.keys.size, h.values.first, h.any? { |pair| pair[1] == "none" }]
ensure
  GC.stress = false
end
[2, 9, 20, 40].each { |n| p run(n) }
def rest(a:, **others) = others
GC.stress = true
kept = (0...12).map { |i| rest(a: i, b: "b#{i}", "c#{i}": [i]) }
GC.stress = false
p kept
