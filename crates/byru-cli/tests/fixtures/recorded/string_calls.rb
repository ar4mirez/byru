# A String's search, `split` and `sub` with Strings: the answers, their class
# and encoding, what a bang form leaves, and `$~` after each, for the calls
# answered where they stand and for the ones beside them that are not.
class Sub < String
end

def text(value)
  case value
  when String then "#{value.class unless value.instance_of?(String)}#{value.b.inspect}:#{value.encoding}#{" frozen" if value.frozen?}"
  when Array then "[#{value.map { |one| text(one) }.join(", ")}]"
  when MatchData then "#{value.regexp.inspect} at #{value.byteoffset(0)} in #{text(value.string)}"
  else value.inspect
  end
end

def show(name)
  "before" =~ /for/
  answer = begin
    text(yield)
  rescue StandardError => e
    e.class.name
  end
  match = $~
  puts "#{name}: #{answer}#{" ~ #{text(match)}" unless match && match[0] == "for"}"
end

RECEIVERS = [
  "", "abcabc", "a.b.c", "héllo wörld", " a b c ", "日本語日本", "a\xffb", "h\xE9llo".b,
  "abcabc".encode("US-ASCII"), "h\xE9llo".dup.force_encoding("ISO-8859-1"),
  "日本ab".encode("Shift_JIS"), "\x82\x61a".dup.force_encoding("Shift_JIS"), Sub.new("abcabc"),
  "abcdefghij" * 7
]
NEEDLES = ["", "a", "abc", "abcabcabc", "c", ".", " ", "é", "l", "本", "\xff", "\xA9", "h\xE9".b, "a".b, "é".encode("ISO-8859-1"), Sub.new("ab")]

RECEIVERS.each_with_index do |receiver, at|
  puts "-- #{text(receiver)}"
  NEEDLES.each do |needle|
    next if !needle.valid_encoding? && receiver.encoding != needle.encoding
    row = [
      -> { receiver.index(needle) }, -> { receiver.index(needle, 1) }, -> { receiver.index(needle, -2) },
      -> { receiver.rindex(needle) }, -> { receiver.include?(needle) }, -> { receiver.end_with?(needle) },
      -> { receiver.delete_suffix(needle) }, -> { receiver.split(needle) }, -> { receiver.split(needle, 2) },
      -> { receiver.split(needle, -1) }
    ]
    answers = row.map do |one|
      text(one.call)
    rescue StandardError => e
      e.class.name
    end
    puts "#{text(needle)}: #{answers.join(" | ")}" if at < 13 || needle == "a"
  end
end

puts "-- starts, limits and defaults"
text = "añb añb"
[0, 1, 3, 6, 7, 8, 100, -1, -7, -8, 2**40, -2**40].each { |start| show("index #{start}") { text.index("b", start) } }
show("index 2**64") { text.index("b", 2**64) }
show("index 1.9") { text.index("b", 1.9) }
[0, 1, 2, 3, 4, -1, 2**31 - 1, -2**31, 2**31, 2**64].each { |limit| show("split #{limit}") { "a,b,,c,,".split(",", limit) } }
[1, 2, 3, -1].each { |limit| show("split chars #{limit}") { "añb".split("", limit) } }
show("split") { " a\tb\n\v c\0 ".split }
show("split runs") { "  a  b  c  ".split(" ") }
class Space
  def to_str = " "
end
[["a  b c", 2], ["a  ", 2], [" a \t b\n\nc d ", 3], ["a b  ", 3]].each do |whole, limit|
  show("split runs #{limit}") { [whole.split(" ", limit), whole.split(nil, limit), whole.split(Space.new, limit)] }
end
show("split nil") { " a b ".split(nil) }
show("split empties") { ",,,".split(",") }
show("start_with? several") { "abc".start_with?("b", "ab") }
show("start_with? none") { "abc".start_with? }
show("start_with? then not a String") { "abc".start_with?("ab", 1) }
show("not a String then start_with?") { "abc".start_with?(1, "ab") }
show("start_with? a broken character") { "\xE3\x81\x82".start_with?("\xE3") }
show("end_with? several") { "abc".end_with?("b", "bc") }

puts "-- bang forms"
[["abcabc", "abc"], ["abcabc", "c"], ["abc", ""], ["é", "é"], ["abcdefghij" * 7, "abcdefghij"]].each do |whole, part|
  %i[delete_prefix! delete_suffix!].each do |name|
    show("#{name} #{part}") { copy = whole.dup; [copy.send(name, part), copy] }
    show("#{name} frozen") { whole.dup.freeze.send(name, part) }
  end
  show("sub! #{part}") { copy = whole.dup; [copy.sub!(part, "<>"), copy] }
  show("gsub! #{part}") { copy = whole.dup; [copy.gsub!(part, "<>"), copy] }
end
show("prefix is itself") { copy = "abc".dup; [copy.delete_prefix!(copy), copy] }
show("sub! by itself") { copy = "abc".dup; [copy.sub!("b", copy), copy] }
show("gsub! itself by itself") { copy = "abc".dup; [copy.gsub!(copy, copy), copy] }
show("frozen, no match") { "abc".dup.freeze.sub!("z", "") }
show("a subclass") { copy = Sub.new("abc"); [copy.delete_prefix!("a"), copy.delete_prefix("b"), copy.sub("b", "x"), copy.split("c")] }

puts "-- sub and gsub"
["abcabc", "a.b.c", "héllo hé", "h\xE9l".b, "abc".encode("US-ASCII"), "日本ab".encode("Shift_JIS"), Sub.new("aba"), "", "abcdefghij" * 7].each do |receiver|
  ["", "a", "é", "zz", /[ab]/, /b?/, /(?<one>a)(x)?/].each do |pattern|
    ["-", "", "ü", "\\0\\0", "\\", "é".encode("ISO-8859-1")].uniq.each do |with|
      next if receiver.encoding == Encoding::BINARY && pattern == "é"
      show("#{pattern.inspect} #{with.b.inspect}") { receiver.sub(pattern, with) } if receiver.size < 9 || with == "-"
      show("#{pattern.inspect} #{with.b.inspect} all") { receiver.gsub(pattern, with) } if with == "-" || with == "\\0\\0"
    end
  end
end

puts "-- the match a String leaves"
"abcabc".sub("bc", "-")
match = $~
puts text(match), match.regexp.equal?(match.regexp), match.names.inspect, match.to_a.inspect, match.pre_match, match.post_match, match.inspect
puts match == "abcabc".match(/bc/), match.hash == "abcabc".match(/bc/).hash, (match[:name] rescue $!.message), (match.begin("name") rescue $!.message)
"a.c a+c".gsub("a+", "-")
puts $~.regexp.inspect, $~.begin(0), $`, $'
copy = "abc".dup
copy.sub!("b", "x")
copy << "d"
puts $~.string, $~.string.frozen?
pattern = "b".dup
"abc".sub(pattern, "")
pattern << "z"
p $~.regexp

def inner = "abc".sub("b", "")
"abc" =~ /c/
inner
p $~
["a", "b"].each { |one| "abc".sub(one, "") }
p $~[0]
def each_line_of(text) = text.split(" ").map { |one| one.sub("a", "-"); $~ && $~.begin(0) }
p each_line_of("abc bca bbb")

puts "-- a gsub of many matches"
[255, 256, 1000].each do |count|
  [",", /,/].each do |pattern|
    long = "é," * count
    answer = long.gsub(pattern, "--")
    puts "#{count} #{pattern.inspect}: #{answer == "é--" * count} #{$~.begin(0)} #{$~.regexp.inspect} #{$~.string == long}"
    "before" =~ /for/
    copy = long.dup
    copy.gsub!(pattern, "")
    puts "#{count} #{pattern.inspect} in place: #{copy == "é" * count} #{$~.begin(0)} #{$~.regexp.inspect} #{$~.string == long}"
  end
end

puts "-- what the program defines"
class Asked < String
  def respond_to?(*args) = (puts "respond_to? #{args.inspect}"; super)
end
show("a subclass's respond_to?") { "abc".sub("b", Asked.new("x")) }
class Hashed < String
  def to_hash = { "b" => "from a hash" }
end
show("a subclass's to_hash") { "abc".sub("b", Hashed.new("x")) }
class Texty
  def to_str = "b"
end
show("to_str") { ["abc".index(Texty.new), "abc".start_with?(Texty.new), "abc".split(Texty.new), "abc".sub(Texty.new, "-"), "abc".sub("a", Texty.new)] }
found = ->(text) { [text.index("b"), text.sub("b", "-"), text.include?("b")] }
show("before") { found.("abc") }
class String
  def index(*) = :mine
  def respond_to_missing?(name, all) = (puts "asked for #{name}, #{all}"; false)
end
show("after") { found.("abc") }
