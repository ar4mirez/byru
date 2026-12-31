# `strip`, `chars`, `dump`, `force_encoding` and a `gsub` of empty matches: the
# answers, their class and encoding, and what a bang form leaves, for the calls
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
    "#{e.class}: #{e.message}"
  end
  match = $~
  puts "#{name}: #{answer}#{" ~ #{text(match)}" unless match && match[0] == "for"}"
end

RECEIVERS = [
  "", " ", "abc", " abc ", "\t\n\v\f\r \0abc\0 \t", "a b", "  é ", " 日本 語 ", "😀 ", " \u3000x\u3000 ", "e\u0301 ",
  " a\xff ", "a\xE3\x81", "a\xE3\x81 ", " a\x80\x80\x80\x80",
  " h\xE9llo ".b, "\xE9 ".b, "\xE9".b, " abc ".encode("US-ASCII"),
  " \xE9 ".dup.force_encoding("ISO-8859-1"), "\xA0a\xA0".dup.force_encoding("ISO-8859-1"), " \x80 ".dup.force_encoding("Windows-1252"),
  " 日本 ".encode("Shift_JIS"), " \x82\x61 ".dup.force_encoding("Shift_JIS"), " 日本 ".encode("EUC-JP"), "é日".encode("GB18030"),
  Sub.new(" abc "), Sub.new("abc"), " #{"abcdefghij" * 7} ", "é" * 40 + " \n",
  "\#{a} \#$a \#@a # #a #", "\"quoted\" \\ \a\b\t\n\v\f\r\e\0\x01\x7f", "\u0080\u07ff\uffff\u{10000}\u{10ffff}"
].freeze

# Broken and wide Strings, with the methods they are not asked here.
ODD = [
  ["\xff", %i[strip]], [" \xff", %i[strip]], ["\xff ", %i[strip]], [" \xffa ", %i[rstrip]], ["\x80a ", %i[rstrip]],
  ["é\x80 ", %i[dump]], ["\xC3 a", %i[rstrip]], [" \xE9 ".dup.force_encoding("US-ASCII"), %i[lstrip]],
  ["a\xE9b ".dup.force_encoding("US-ASCII"), %i[strip rstrip]], ["\x82 ".dup.force_encoding("Shift_JIS"), %i[strip]],
  ["a\u00e9".encode("UTF-16LE"), %i[strip rstrip dump]], ["a😀".encode("UTF-16BE"), %i[strip lstrip rstrip dump]],
  ["aé".encode("UTF-32LE"), %i[strip rstrip dump]]
].freeze

CALLS = {
  strip: ->(receiver) { receiver.strip }, lstrip: ->(receiver) { receiver.lstrip }, rstrip: ->(receiver) { receiver.rstrip },
  chars: ->(receiver) { receiver.chars }, dump: ->(receiver) { receiver.dump }
}.freeze
BANGS = {
  strip: ->(receiver) { receiver.strip! }, lstrip: ->(receiver) { receiver.lstrip! }, rstrip: ->(receiver) { receiver.rstrip! }
}.freeze
(RECEIVERS.map { |receiver| [receiver, []] } + ODD).each do |receiver, left|
  puts "-- #{text(receiver)}"
  CALLS.each { |name, call| show(name) { call.(receiver) } unless left.include?(name) }
  BANGS.each { |name, call| show("#{name}!") { copy = receiver.dup; [call.(copy), copy] } unless left.include?(name) }
end

puts "-- frozen, chilled, shared and itself"
%i[strip! lstrip! rstrip!].each do |name|
  [" a ", "a"].each { |whole| show("#{name} frozen") { whole.dup.freeze.send(name) } }
end
def bang(text) = text.strip!
show("strip! frozen there") { bang(" a ".dup.freeze) }
show("strip! after") { [bang(" a ".dup), bang("a".dup)] }
long = "  #{"abcdefghij" * 20}  "
part = long.byteslice(1, 150)
show("shared") { [part.strip!, part.size, long.size, long[0, 4]] }
stripped = long.strip
stripped << "x"
show("a copy of its own") { [stripped[-3..], long[-3..], long.size] }
all = long.chars
all[2] << "!"
show("characters of their own") { [all[2], long[2], all[3].frozen?] }
show("emptied") { copy = " \0 ".dup; [copy.strip!, copy, copy << "x"] }
show("with selectors") { [" xax ".strip(" x"), "xax".lstrip("x"), "xax".rstrip("x"), ("xax".strip("é".encode("UTF-16LE")) rescue $!.class)] }
show("arguments") { ["a".chars(1), 1] }
show("dump arguments") { "a".dump(1) }
show("chars with a block") { seen = []; ["aé".chars { |c| seen << c }, seen] }

puts "-- force_encoding"
class Named
  def to_str = (puts("to_str"); "UTF-8")
end
[
  Encoding::UTF_8, Encoding::BINARY, Encoding::US_ASCII, Encoding::Shift_JIS, Encoding::UTF_16LE, Encoding::UTF_16, Encoding::UTF_7,
  "UTF-8", "utf-8", "ascii-8bit", "Binary", "ASCII", "646", "sjis", "CP1252", "eucJP", "utf-8".b, Sub.new("UTF-8"),
  "locale", "external", "FileSystem", "", " UTF-8", "nope", "é", nil, 1, :"UTF-8", Named.new
].each do |encoding|
  shown = encoding.is_a?(Named) ? "a Named" : encoding.inspect
  show("to #{shown}") { copy = "é".dup; [copy.force_encoding(encoding), copy.equal?(copy.force_encoding(encoding)), copy.valid_encoding?] }
  show("new #{shown}") { String.new("é", encoding: encoding) } unless encoding.nil?
end
show("a subclass") { Sub.new("é").force_encoding("BINARY") }
show("frozen") { "é".dup.freeze.force_encoding(Encoding::BINARY) }
show("frozen, the same") { "é".dup.freeze.force_encoding(Encoding::UTF_8) }
show("frozen, no such") { "é".dup.freeze.force_encoding("nope") }
show("no argument") { "é".dup.force_encoding }
show("a Symbol's") { name = :"é".to_s; [name.force_encoding("BINARY"), :"é".to_s] }
shared = "é" * 40
show("shared") { [shared.byteslice(0, 80).force_encoding("BINARY").size, shared.size] }
show("a Hash's key") { key = "é"; table = { key => 1 }; [table.keys[0].encoding.to_s, (table.keys[0].force_encoding("BINARY"))] }
class Unlike
  def initialize = @__index__ = 0
end
show("something with an index") { "é".dup.force_encoding(Unlike.new) rescue $!.class }

puts "-- empty matches"
PATTERNS = [//, /b*/, /x*/, /(?=b)/, /(?<=b)/, /(?<=[A-Z])(?=[A-Z][a-z])|(?<=[a-z\d])(?=[A-Z])/, /\b/, /$/, /^/, /\z/, /\A/, /(?<one>b)|(?=c)/, /é*/, /\G/, /(b)?/].freeze
["", "abc", "bbb", "abcb", "ActiveRecordHTTPBase", "éaé日", "a\nb\n", "abc".b, "h\xE9".b, "abc".encode("US-ASCII"), "日b".encode("Shift_JIS"), Sub.new("abc"), "a\xffb"].each do |receiver|
  PATTERNS.each do |pattern|
    next if pattern == /é*/ && receiver.encoding != Encoding::UTF_8
    ["-", "", "é", "[\\0]"].each do |with|
      next if with == "é" && receiver.encoding != Encoding::UTF_8
      show("#{text(receiver)} #{pattern.inspect} #{with.inspect}") { receiver.gsub(pattern, with) }
    end
    show("#{text(receiver)} #{pattern.inspect} in place") { copy = receiver.dup; [copy.gsub!(pattern, "_"), copy] }
  end
end
show("frozen") { "abc".dup.freeze.gsub!(/x*/, "-") }
show("frozen, no match") { "abc".dup.freeze.gsub!(/(?=x)/, "-") }
show("captures after") { "aBcD".gsub(/(?<=([a-z]))(?=([A-Z]))/, "_"); [$1, $2, $`, $', $~.begin(0), $~.pre_match] }
[254, 255, 256, 600].each do |count|
  show("#{count} characters") { whole = "é" * count; whole.gsub(//, "-") == "-" + "é-" * count }
end
def inner(text) = text.gsub(/(?=b)/, "-")
"xyz" =~ /y/
inner("abc")
p $~[0]
seen = %w[ab ba cc].map { |one| one.gsub(/(?=b)/, "-") && $~&.begin(0) }
p seen, $~&.begin(0)
threads = 3.times.map { |n| Thread.new { ("a" * n + "b").gsub(/(?=b)/, "-"); $~.begin(0) } }
p threads.map(&:value)
fiber = Fiber.new { "aab".gsub(/(?=b)/, "-"); Fiber.yield $~.begin(0); $~.begin(0) }
p [fiber.resume, ("b".gsub(/(?=b)/, "-"); $~.begin(0)), fiber.resume]
slow = Regexp.new("(?=b)", timeout: 5)
show("a time limit of its own") { "abcb".gsub(slow, "-") }
Regexp.timeout = 5
show("a time limit") { "abcb".gsub(/(?=b)/, "-") }
Regexp.timeout = nil

puts "-- through a Symbol, a Method and send"
p %w[\ a b\ ].map(&:strip), ["ab", "é"].flat_map(&:chars), " a ".method(:strip).call, "a\n".public_send(:dump), "a".dup.send(:force_encoding, "BINARY").encoding
p " a ".then { |s| s&.strip }, nil&.strip
p "ab".enum_for(:chars).to_a, "é".method(:chars).arity.class

puts "-- a program's own"
module Louder
  refine String do
    def strip = "refined"
    def chars = ["refined"]
  end
end
module Uses
  using Louder
  def self.call(text) = [text.strip, text.chars, text.dump]
end
def plain(text) = [text.strip, text.chars, text.dump, text.dup.force_encoding("BINARY").encoding]
p Uses.call(" a "), plain(" a ")
class Sub
  def strip = "of Sub"
  def dump = super + "!"
end
p plain(Sub.new(" a ")), plain(" a "), Sub.new(" a ").strip!
one = " a ".dup
def one.strip = "one's own"
p plain(one), plain(" b ")
# What the bodies might ask, replaced one at a time: the first call at a site
# asks what the later ones do.
[
  [String, %i[+@ b valid_encoding?]], [Integer, %i[& | << >>]], [Encoding, %i[ascii_compatible?]], [Hash, %i[[]]]
].each do |owner, names|
  names.each do |name|
    kept = owner.instance_method(name)
    watching = asked = false
    site = eval("->(text, name) { [text.dump, text.dup.force_encoding(name)] }")
    owner.define_method(name) do |*arguments|
      asked = true if watching
      kept.bind_call(self, *arguments)
    end
    seen = 4.times.map do
      asked = false
      watching = true
      answer = site.call("a\u00e9\u{1f600}\n", "ascii-8bit")
      watching = false
      [text(answer), asked]
    end
    owner.define_method(name, kept)
    puts "#{owner}##{name}: #{seen.uniq.inspect}"
  end
end
class String
  alias old_lstrip lstrip
  alias old_rstrip rstrip
  alias old_each_char each_char
  def lstrip(*) = raise("lstrip asked")
  def rstrip(*) = raise("rstrip asked")
  def each_char(*) = raise("each_char asked")
end
module Kernel
  alias old_format format
  def format(*) = raise("format asked")
end
p plain(" é\0 "), " a ".dup.strip!
class String
  def strip = "replaced"
  def chars = :chars
  def dump = :dump
  def force_encoding(*) = :relabelled
end
p " a ".strip, "a".chars, "a".dump, "a".force_encoding("BINARY"), " a ".dup.strip!, String.new("a", encoding: "BINARY").encoding
