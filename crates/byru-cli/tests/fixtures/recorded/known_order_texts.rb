# Sorts of Strings by their first bytes: what they share, where they end, NUL
# bytes, the same bytes in two encodings, and many that are equal.
def numbers(count, most)
  state = 12_345
  Array.new(count) { state = (state * 1_103_515_245 + 12_345) % 2_147_483_648; state / 7 % most }
end

def digest(list) = list.each_with_index.sum { |e, at| at * e.sum + e.bytesize }

SHAPES = {
  digits: ->(n, _) { n.to_s },
  shared: ->(n, _) { "a prefix that all of them share, " + n.to_s },
  two: ->(n, i) { (i.odd? ? "https://example.com/" : "http://example.org/path/") + n.to_s },
  nested: ->(n, _) { "abcdefgh" * (n % 30) + "abcdefghi"[0, n % 9] },
  ended: ->(n, _) { "ab" + "\0" * (n % 12) },
  ended_in: ->(n, i) { ("ab" + "\0" * (n % 12)).force_encoding(%w[UTF-8 BINARY US-ASCII][i % 3]) },
  nuls: ->(n, _) { n.to_s(2).tr("0", "\0").rjust(n % 23, "\0") },
  short: ->(n, _) { (97 + n % 5).chr * (n % 3) },
  high: ->(n, _) { [n % 256, n % 7, 255].pack("C*").force_encoding("UTF-8") },
  accents: ->(n, _) { "é" * (n % 4) + "ü#{n}" },
  equal: ->(_, _) { "every one the same" },
  up: ->(_, i) { "%06d" % i },
  down: ->(_, i) { "%06d" % (99_999 - i) },
  ascii: ->(n, i) { n.to_s.force_encoding(%w[UTF-8 BINARY US-ASCII EUC-JP][i % 4]) }
}

SHAPES.each do |name, make|
  [2, 3, 8, 9, 20, 21, 100, 3000].each do |count|
    list = numbers(count, 100_000).each_with_index.map { |n, i| make.(n, i) }
    before = list.dup
    sorted = list.sort
    same = [list.sort_by { |e| e }, list.dup.sort!, list.min(count), list.max(count).reverse].map { |other| other == sorted }
    puts "#{name} #{count} #{digest(sorted)} #{same.uniq} #{sorted.each_cons(2).all? { |a, b| (a <=> b) <= 0 }} #{list == before}"
  end
end

# Bytes that are not ASCII, equal in two encodings, are in the encodings' order.
list = Array.new(40) { |i| (i.even? ? "é#{i / 8}" : "é#{i / 8}".b) }
p list.sort.map { |e| [e.b, e.encoding] }
# And in two that hold ASCII differently there is no one order.
wide = Array.new(30) { |i| ("ab" * (i % 5)).dup.force_encoding(i.even? ? "UTF-16LE" : "UTF-8") }
p digest(wide.sort)

# A subclass, a singleton class and what is no String are asked.
class Shout < String
  def <=>(other) = -super
end
p Array.new(12) { |i| Shout.new((i * 5 % 12).to_s) }.sort
begin
  (Array.new(30, &:to_s) << nil).sort
rescue ArgumentError => error
  puts error.message
end

class String
  alias plain <=>
  def <=>(other) = -plain(other)
end
p Array.new(25) { |i| (i * 7 % 25).to_s }.sort
