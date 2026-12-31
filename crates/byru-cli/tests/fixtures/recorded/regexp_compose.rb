# What a regexp made of other regexps and Strings is: its encoding, whether it
# is fixed to it, and which mixes are refused, with which message.
VALUES = {
  "ascii re" => /a/,
  "ascii /n" => /a/n,
  "ascii /u" => /a/u,
  "ascii /e" => /a/e,
  "binary re" => /[\xC2-\xDF]/n,
  "utf8 re" => /é/,
  "escaped u" => /\u00e9/,
  "property" => /\p{Alpha}/,
  "euc re" => Regexp.new("\xA4\xA2".dup.force_encoding("EUC-JP")),
  "latin re" => Regexp.new("\xE9".dup.force_encoding("ISO-8859-1")),
  "utf16 re" => Regexp.new("a".encode("UTF-16LE")),
  "ascii str" => "a",
  "ascii bin str" => "a".b,
  "ascii sjis str" => "a".dup.force_encoding("Shift_JIS"),
  "empty str" => "",
  "empty bin str" => "".b,
  "utf8 str" => "é",
  "binary str" => "\xC3".b,
  "latin str" => "\xE9".dup.force_encoding("ISO-8859-1"),
  "us-ascii high" => "\xE9".dup.force_encoding("US-ASCII"),
  "broken utf8" => "\xC3",
  "utf16 str" => "a".encode("UTF-16LE"),
  "dummy str" => "a".encode("UTF-16"),
  "escape str" => '\xff',
  "escape bin str" => '\xff'.b,
  "escape latin str" => '\xff'.dup.force_encoding("ISO-8859-1"),
  "\\u str" => '\u00e9',
  "\\u bin str" => '\u00e9'.b,
  "\\p str" => '\p{Alpha}',
  "\\p bin str" => '\p{Alpha}'.b,
  "symbol" => :é,
  "integer" => 12,
  "nil" => nil,
}

def shown(string) = string.b.inspect

def answer
  re = yield
  "#{re.encoding} fixed=#{re.fixed_encoding?} options=#{re.options} #{shown(re.source)} to_s=#{re.to_s.encoding} frozen=#{re.frozen?}"
rescue SyntaxError, StandardError => e
  "#{e.class}: #{shown(e.message)}"
end

# Prints the answers under `label`, each with what gives it.
def table(label, cases)
  puts label
  cases.group_by { |_, answer| answer }.each { |answer, same| puts "  #{answer}: #{same.map(&:first).join(", ")}" }
end

# An answer without the source, for the tables of pairs.
def kind(&block) = answer(&block).sub(/ "(?:[^"\\]|\\.)*" to_s/m, ' to_s').sub(%r{: /.*/"\z}m, '"')

TEMPLATES = {
  "/\#{x}/" => ->(x) { /#{x}/ },
  "/\#{x}/n" => ->(x) { /#{x}/n },
  "/\#{x}/u" => ->(x) { /#{x}/u },
  "/\#{x}/e" => ->(x) { /#{x}/e },
  "/\#{x}/s" => ->(x) { /#{x}/s },
  "/\#{x}/ix" => ->(x) { x.equal?(VALUES["dummy str"]) ? /a/ : /#{x}/ix },
  "/b\#{x}c/" => ->(x) { /b#{x}c/ },
  "/b\#{x}c/n" => ->(x) { /b#{x}c/n },
  "/b\#{x}c/u" => ->(x) { /b#{x}c/u },
  "/é\#{x}/" => ->(x) { /é#{x}/ },
  "/\#{x}é/" => ->(x) { /#{x}é/ },
  "/\#{x}é/u" => ->(x) { /#{x}é/u },
  "/\\u00e9\#{x}/" => ->(x) { /\u00e9#{x}/ },
  "/\\xff\#{x}/n" => ->(x) { /\xff#{x}/n },
  "/\#{x}\\xff/n" => ->(x) { /#{x}\xff/n },
  "/\#{x}\\p{Alpha}/" => ->(x) { /#{x}\p{Alpha}/ },
}
TEMPLATES.each do |shape, block|
  table(shape, VALUES.map { |name, x| [name, answer { block.(x) }] })
end
# `/o` keeps the first answer, and an error is not an answer.
table("/\#{x}/o", VALUES.map { |name, x| [name, answer { eval("/\#{x}/o") }] })

# Two parts, every pair.
VALUES.each do |a, x|
  table("/\#{x}\#{y}/ #{a}", VALUES.map { |b, y| [b, kind { /#{x}#{y}/ }] })
end
%w[utf8\ re binary\ re utf8\ str binary\ str].each do |a|
  %w[utf8\ re binary\ re utf8\ str binary\ str].each do |b|
    x, y = VALUES.values_at(a, b)
    puts "/\#{x}\#{y}/n #{a}, #{b}: #{answer { /#{x}#{y}/n }}"
    puts "/\#{x}\#{y}/u #{a}, #{b}: #{answer { /#{x}#{y}/u }}"
  end
end

{
  "new(source)" => ->(_, source) { Regexp.new(source) },
  "new(source, 16)" => ->(_, source) { Regexp.new(source, Regexp::FIXEDENCODING) },
  "new(source, 32)" => ->(_, source) { Regexp.new(source, Regexp::NOENCODING) },
  "new(x)" => ->(x, _) { Regexp.new(x) },
  "new(to_s)" => ->(x, _) { Regexp.new(x.to_s) },
  "union(x)" => ->(x, _) { Regexp.union(x) },
}.each do |shape, block|
  table(shape, VALUES.map { |name, x| [name, answer { block.(x, x.is_a?(Regexp) ? x.source : x) }] })
end
VALUES.each do |a, x|
  table("union(x, y) #{a}", VALUES.map { |b, y| [b, kind { Regexp.union(x, y) }] })
end

# What it matches.
A = /[\xC2-\xDF]/n
puts [/#{A}/.match?("\xC3".b), /#{A}/ =~ "a\xC3".b, /#{A}[\x80-\xBF]/n.match("x\xC3\xA9".b)&.begin(0)].inspect
["é", "a", "\xC3".b, "\xC3"].each do |text|
  puts "match #{shown(text)} #{text.encoding}: " + begin
    /#{A}/.match?(text).inspect
  rescue StandardError => e
    "#{e.class}: #{e.message}"
  end
end

# A `to_s` of its own.
class Own; def to_s = "[\xC2]".b; end
puts answer { /#{Own.new}/ }
class Sub < String; end
puts answer { /#{Sub.new("é")}/ }
def once(x) = /#{x}/o
puts [once(A).encoding, once(/b/).equal?(once("c"))].inspect
puts(/#{}/.source.inspect, /#{}/.encoding)
"é" =~ /(?<n>#{"é"})/ and puts $~[:n]
if "xé" =~ /#{"é"}/ then puts $~.begin(0) end
