# The Array methods that answer where they are called, collecting at every
# allocation: each makes its answer from elements only the receiver, or an
# argument nothing else holds, keeps alive (#131).
class Sub < Array; end

class Word < String; end

def fill = Array.new(8) { "filler" * 3 }

def check(name)
  GC.stress = true
  answer = yield
  GC.stress = false
  fill
  puts "#{name}: #{answer.inspect}"
ensure
  GC.stress = false
end

def words(n) = Array.new(n) { |i| "word-#{i % 5}-#{"x" * 30}" }

2.times do
  check(:join) { words(6).join("s" * 20).size }
  check(:join_sub) { Sub.new(words(3)).join(Word.new("+")) }
  check(:join_one) { [Word.new("only" + "x" * 30)].join }
  check(:join_none) { [].join("-") }
  check(:flatten) { [words(2), [words(1), [[words(3)]]], "z" * 30].flatten }
  check(:flatten_sub) { Sub[Sub.new(words(2)), "y" * 30].flatten }
  check(:flatten_classes) { [Class.new, [Class.new(Array)]].flatten.map(&:class) }
  check(:flatten_singleton) { s = +"single"; def s.x = 1; a = [s, [s]]; def a.x = 1; a.flatten.map(&:x) }
  check(:union) { words(7) | Sub.new(words(9)) }
  check(:union_words) { [Word.new("a" * 30)] | ["b" * 30, "a" * 30] }
  check(:union_objects) { ([Object.new, Object.new] | [Object.new]).map(&:class) }
  check(:uniq!) { a = words(12); [a.uniq!.equal?(a), a] }
  check(:uniq_sub) { a = Sub.new(words(12)); a.shift; a.uniq!; a << "new" * 10; a }
  check(:uniq_nil) { words(4).uniq! }
  check(:include) { [words(5).include?("word-4-" + "x" * 30), [Class.new, Class.new].include?(Class.new)] }
  check(:push) { a = Sub.new; 40.times { |i| a << "e#{i}" * 9 }; [a.size, a.first, a.last, a.uniq.size] }
  check(:push_singleton) { a = []; def a.x = 1; 20.times { |i| a.push(i.to_s * 20) }; a.map(&:size) }
  check(:walk) { words(5).map { |w| w + "!" }.select { |w| w.size > 3 }.each { |w| w << "?" } }
end
