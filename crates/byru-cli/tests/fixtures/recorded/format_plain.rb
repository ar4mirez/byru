# `format` and `String#%` over the forms the engine writes in one pass, and the
# ones on every side of those. Rows that are many are printed as a digest, with
# the rows themselves under ARGV[0], so a difference can be found.
require "digest"

def show
  value = yield
  "#{value.inspect} #{value.encoding} #{value.class} #{value.frozen?}"
rescue Exception => e
  "#{e.class}: #{e.message}"
end

def table(name)
  rows = []
  yield rows
  puts rows if [name, "all"].include?(ARGV[0])
  puts "#{name}: #{rows.size} rows, #{Digest::MD5.hexdigest(rows.join("\n"))}"
end

FLAGS = (0..5).flat_map { |n| ["-", "+", " ", "0", "#"].combination(n).map(&:join) } + ["00", "0-+", "--", "#0 "]
NUMBERS = [0, 1, 7, 8, 9, 10, 15, 16, 65, 255, 256, 4096, 2**31, 2**62 - 1, 2**62, 2**63, 2**64, 10**30].flat_map { |n| [n, -n] }.uniq
WIDTHS = ["", "1", "3", "12", ".", ".0", ".1", ".5", "12.0", "12.5", "3.8", "70.66"]
"diuxXobB".each_char do |conversion|
  table("integers #{conversion}") do |rows|
    FLAGS.each do |flags|
      WIDTHS.each do |width|
        format = "<%#{flags}#{width}#{conversion}>"
        numbers = conversion =~ /[xXobB]/ && flags.include?("0") && width =~ /\.|12/ ? NUMBERS.reject(&:negative?) : NUMBERS
        rows << "#{format} #{numbers.map { |n| format % n }.join(" ")}"
      end
    end
  end
end

WORDS = ["", "a", "hello", "héllo", "日本", "h\xff", "abc".b, "abc".encode("US-ASCII"), "abc".encode("EUC-JP")]
OTHERS = ["日本".encode("EUC-JP"), "\xff".b, "h\xe9".dup.force_encoding("ISO-8859-1")]
table("strings") do |rows|
  FLAGS.each do |flags|
    WIDTHS.each do |width|
      WORDS.each { |word| rows << "%#{flags}#{width}s #{word.b.inspect} #{show { "<%#{flags}#{width}s>" % word }}" }
    end
  end
end

FORMATS = ["%s", "%s|%s", "é%s", "é%s%5s", "%%", "é%%", "plain", ""]
ENCODINGS = %w[UTF-8 US-ASCII BINARY ISO-8859-1 Shift_JIS EUC-JP]
table("encodings") do |rows|
  FORMATS.each do |format|
    ENCODINGS.each do |encoding|
      tagged = format.dup.force_encoding(encoding)
      (WORDS + OTHERS).each { |word| rows << "#{tagged.b.inspect} #{encoding} #{show { tagged % [word, word] }}" }
      rows << "#{tagged.b.inspect} #{encoding} #{show { tagged % 7 }} #{show { tagged % [] }}"
    end
  end
end

puts "-- malformed, and values of every kind"
VALUES = [5, -5, 1.5, -2.9, nil, true, :sym, "12", "0x1f", "5x", 3r, Float::NAN, [], [1], [[1]], {}, { a: 1 }, Object]
["%", "%5", "%-", "%\n", "%\0", "% ", "%y", "%0-5d", "%5.3.2d",
 "%1$d", "%2$d", "%1$d %d", "%<a>d", "%{a}", "%<a", "%p", "%+x",
 "% x", "%d", "%s", "%x", "%#x", "%d%", "%s %"].each do |format|
  puts "#{format.inspect} #{VALUES.map { |value| show { format % (value.is_a?(Array) ? value : [value]) } }.join(" ; ")}"
  puts "#{format.inspect} #{VALUES.map { |value| show { format % value } }.join(" ; ")}"
end
puts show { ("%10000d" % 1).size.to_s }, show { ("%.10000d" % 1).size.to_s }, show { ("%9999d" % 1).size.to_s }

puts "-- too few and too many"
[["%d", []], ["%d %d", [1]], ["%d", [1, 2]], ["none", [1]], ["%%", [1]], ["%s", ["a", "b"]], ["none", [{}]], ["none", [{}, 1]]].each do |format, args|
  puts show { format(format, *args) }
  begin
    old, $DEBUG = $DEBUG, true
    $stderr = File.open(File::NULL, "w")
    shown = show { format % args }
  ensure
    $DEBUG = old
    $stderr = STDERR
  end
  puts shown
end

puts "-- what the program defines"
class Loud
  def initialize(name) = @name = name
  def to_s = (print("to_s(#{@name}) "); @name)
end
class Shout < String
  def to_s = raise("not asked")
  def to_str = raise("not asked")
  def encoding = raise("not asked")
end
class List
  def to_ary = [3, "x"]
end
puts show { "%s-%5s-%.1s" % [Loud.new("ab"), Loud.new("cd"), Loud.new("ef")] }
puts show { "%s" % Loud.new(5) }.sub(/0x\h+/, "0x")
puts show { "%s %s" % [Loud.new("ab")] }
puts show { Shout.new("%s|%4s") % [Shout.new("a"), Shout.new("b")] }
puts show { "%d %s" % List.new }
puts show { "%s".freeze % "x".freeze }
same = "same"
puts ("%s" % same).equal?(same), ("plain" % []).frozen?
puts show { sprintf("%02x%02x", 1, 255) }, show { Kernel.format("%-4s|", "é") }
class Text
  def to_str = "%d!"
end
puts show { format(Text.new, 4) }, show { format(nil, 4) }, show { format(5) }

class Integer
  alias plain_to_s to_s
  def to_s(*base) = "(#{plain_to_s(*base)})"
  def inspect = "[#{plain_to_s}]"
  def to_int = raise("not asked")
end
puts "%d %x %5d" % [1, 31, 7], "%s %p" % [4, 5]
class Integer
  alias to_s plain_to_s
end
class String
  alias plain_to_s to_s
  def to_s = "[#{plain_to_s}]"
end
puts "%s %5s" % ["a", "b"]
class String
  alias to_s plain_to_s
end
class Integer
  def to_ary = [self + 1]
end
puts "%d" % 1
