# `sub`, `gsub` and their bang forms where nothing matches, and `$~` after.
require "digest"

def table(name)
  rows = []
  yield rows
  puts rows if [name, "all"].include?(ARGV[0])
  puts "#{name}: #{rows.size} rows, #{Digest::MD5.hexdigest(rows.join("\n"))}"
end

def shown(value, receiver)
  text = value.is_a?(String) ? "#{value.b.inspect} #{value.encoding}" : value.inspect
  "#{text} #{value.class} #{value.frozen?} #{value.equal?(receiver)}"
end

# The answer, the receiver after, and what the match left behind.
def try(receiver)
  "before" =~ /e(f)/
  answer = begin
    shown(yield, receiver)
  rescue Exception => e
    e.class.name
  end
  "#{answer} #{receiver.b.inspect}"
end

class Sub < String
end

SUBJECTS = ["", "abc", "héllo", "a.b", "abcabc", "a\xffb", "abc".b, "\xff\xfe".b, "abc".encode("US-ASCII"), "日本".encode("EUC-JP"), "\x82\x61".dup.force_encoding("Shift_JIS"), Sub.new("abc"), "h\xe9".dup.force_encoding("ISO-8859-1")]
PATTERNS = ["", "a", "zz", ".", "é", "é".b, "\xff", "\xff".b, "a".b, "é".encode("ISO-8859-1"), "日".encode("EUC-JP"), Sub.new("zz"),
            /zz/, /b/, /é/, /\xff/n, /z*/, /$/, /(?<n>zz)/, /\Az/, nil, 5, :a]
REPLACEMENTS = ["", "é", "\\0", Sub.new("y"), { "a" => "1" }, 5, nil]
%i[sub gsub sub! gsub!].each do |method|
  table(method.to_s) do |rows|
    SUBJECTS.each do |subject|
      PATTERNS.each do |pattern|
        # Only what is not there, in a String that is broken.
        next if !subject.valid_encoding? && String === pattern && (subject.b.include?(pattern.b) || !Encoding.compatible?(subject, pattern))
        REPLACEMENTS.each do |replacement|
          receiver = subject.dup
          rows << "#{subject.b.inspect} #{subject.encoding} #{pattern.inspect.b.inspect} #{replacement.inspect} #{try(receiver) { receiver.__send__(method, pattern, replacement) }}"
        end
        receiver = subject.dup
        rows << "#{subject.b.inspect} #{pattern.inspect.b.inspect} block #{try(receiver) { receiver.__send__(method, pattern) { |found| "<#{found.b}>" } }}"
      end
    end
  end
end

puts "-- the last match"
subject = "hello"
[["zz"], [/zz/], ["l"], [/(l)(l)/], [/x|/]].each do |pattern,|
  [->(s) { s.sub(pattern, "") }, ->(s) { s.gsub(pattern, "") }, ->(s) { s.dup.sub!(pattern, "") }, ->(s) { s.dup.gsub!(pattern, "") },
   ->(s) { s.sub(pattern) { "" } }, ->(s) { s.gsub(pattern) { "" } }, ->(s) { s.sub(pattern, {}) }, ->(s) { s.gsub(pattern, {}) }].each do |call|
    "before" =~ /e(f)/
    call.(subject)
    puts [$~.to_a, $&, $1, $+, $`, $', Regexp.last_match.to_a].inspect
  end
end
def in_place(pattern)
  "before" =~ /e(f)/
  "hello".sub(pattern, "")
  first = [$~, $1]
  "before" =~ /e(f)/
  "hello".gsub(pattern) { raise "not asked" }
  [first, $~, $&].inspect
end
puts in_place(/zz/), in_place("zz")
"before" =~ /e(f)/
puts "hello".gsub(/zz/).to_a.inspect, "hello".gsub("zz").to_a.inspect, "hello".gsub("l").with_index.map { |found, at| "#{found}#{at}" }.inspect

puts "-- frozen, given and asked"
def error = yield.inspect rescue "#{$!.class}: #{$!.message}"
puts error { "abc".freeze.sub("zz", "").frozen? }, error { "abc".freeze.sub!("zz", "") }, error { "abc".freeze.gsub!(/zz/, "") }
puts error { "abc".sub("zz") }, error { "abc".sub("zz", 5) }, error { "abc".sub(5, 5) }, error { "abc".gsub!("zz", nil) }
class Asked
  def initialize(name, answer) = (@name, @answer = name, answer)
  def to_str = (print("#{@name}.to_str "); @answer)
end
puts error { "abc".sub(Asked.new("pattern", "zz"), Asked.new("text", "x")) }, error { "abc".gsub(Asked.new("pattern", "b"), Asked.new("text", "x")) }, error { "abc".sub(Asked.new("pattern", 5), "") }
class Table
  def to_hash = (print("to_hash "); { "b" => 2 })
end
puts error { "abc".sub("zz", Table.new) }, error { "abc".gsub("b", Table.new) }
s = "abc"
t = s.sub("zz", "")
t << "d"
puts s, t
big = "ab" * 5000
u = big.sub("zz", "")
u << "!"
puts big.size, u.size
