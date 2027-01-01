# A store whose key and value nothing else holds, with a collection at every
# allocation, and into a Hash that has lived through several (#131).
class Plain; end
class Own; attr_reader :id; def initialize(id) = @id = id; def hash = @id % 5; def eql?(o) = @id == o.id; end
def put(hash, key, value) = hash[key] = value
old = { first: "first" }
5.times { GC.start }
GC.stress = true
all = [{}, old, {}.compare_by_identity]
24.times do |i|
  all.each do |hash|
    put(hash, "key #{i}", "value #{i}")
    put(hash, :"sym#{i}", "symbol #{i}") if i < 4
    put(hash, Class.new, "class #{i}")
    put(hash, Plain.new, "plain #{i}")
    put(hash, Own.new(i), "own #{i}")
    put(hash, i, "integer #{i}")
    put(hash, i, "again #{i}")
  end
end
6.times { |i| eval("old['cold' + i.to_s] = 'cold ' + i.to_s; old[Class.new] = 'cold class ' + i.to_s") }
GC.stress = false
GC.start
all.each do |hash|
  puts hash.size
  puts hash.values.join(",")
  puts hash.keys.map { |key| key.is_a?(String) || key.is_a?(Symbol) || key.is_a?(Integer) ? key.to_s : key.is_a?(Class) ? "class" : key.class.to_s }.join(",")
  puts hash.keys.select { |key| key.is_a?(Class) || key.is_a?(Plain) }.all? { |key| hash.key?(key) }
end
