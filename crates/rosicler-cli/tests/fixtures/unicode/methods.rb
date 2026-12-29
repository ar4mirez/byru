# The String methods that read Unicode's tables, over every encoding, with
# broken bytes, frozen receivers, subclasses and bad arguments. `methods.out`
# beside this file is what ruby 4.0.9 prints; regenerate it with
#
#   ruby crates/rosicler-cli/tests/fixtures/unicode/methods.rb > crates/rosicler-cli/tests/fixtures/unicode/methods.out
def show(value)
  case value
  when String then "#{value.encoding}:#{value.b.unpack1("H*")}"
  when Array then "[#{value.map { |each| show(each) }.join(" ")}]"
  else value.inspect
  end
end

def try(label)
  puts "#{label}: #{show(yield)}"
rescue Exception => e
  puts "#{label}: #{e.class}: #{e.message.b.inspect}"
end

class Text < String; end

FORMS = %i[nfc nfd nfkc nfkd].freeze
SAMPLES = {
  "ascii" => "plain", "empty" => "", "composed" => "\u00e9\u1e9b\u0323",
  "decomposed" => "e\u0301 q\u0307\u0323", "hangul" => "\ud55c\u1112\u1161\u11ab",
  "compat" => "\ufb01\u2460\uff21\u00bd", "excluded" => "\u0958\u2126\u212b",
  "astral" => "\u{1d15e}\u{2f800}\u{1f468}\u200d\u{1f469}",
  "marks" => "a\u0315\u0300\u05ae\u0300\u0062"
}.freeze

# CESU-8, UTF-8 with a character past U+FFFF as its two surrogates.
def encode(text, encoding)
  return text.encode(encoding) unless encoding == "CESU-8"
  text.each_char.map do |char|
    next char.b if char.ord < 0x10000
    char.encode("UTF-16BE").unpack("n*").map { |unit| [0xe0 | unit >> 12, 0x80 | unit >> 6 & 0x3f, 0x80 | unit & 0x3f].pack("C*") }.join
  end.join.force_encoding(encoding)
end

puts Encoding::UNICODE_VERSION
SAMPLES.each do |name, text|
  %w[UTF-8 UTF-16LE UTF-16BE UTF-32LE UTF-32BE GB18030 UCS-2BE UCS-4LE].each do |encoding|
    string = text.encode(encoding)
    FORMS.each do |form|
      try("#{name} #{encoding} #{form}") { string.unicode_normalize(form) }
      try("#{name} #{encoding} #{form}?") { string.unicode_normalized?(form) }
    end
  rescue EncodingError => e
    puts "#{name} #{encoding}: #{e.class}"
  end
end

# The encodings normalization refuses, or passes through.
Encoding.list.each do |encoding|
  string = "a".dup.force_encoding(encoding)
  try("normalize #{encoding}") { string.unicode_normalize }
  try("normalized? #{encoding}") { string.unicode_normalized? }
end
%w[UTF-8 US-ASCII UTF-16LE UTF-16BE UTF-32LE GB18030 ISO-8859-1].each do |encoding|
  ["\xff", "\xc3", "a\xff\xff", "\x00\xd8", "\x00\xdc\x00\x00", "\x81\x30"].each do |bytes|
    string = bytes.dup.force_encoding(encoding)
    try("broken #{encoding} #{bytes.unpack1("H*")}") { string.unicode_normalize }
    try("broken? #{encoding} #{bytes.unpack1("H*")}") { string.unicode_normalized? }
  end
end

# Arguments.
[:nope, "nfc", nil, 1].each do |form|
  try("form #{form.inspect}") { "e\u0301".unicode_normalize(form) }
  try("form? #{form.inspect}") { "e\u0301".unicode_normalized?(form) }
  try("form! #{form.inspect}") { "e\u0301".dup.unicode_normalize!(form) }
  try("ascii form #{form.inspect}") { "e".dup.force_encoding("US-ASCII").unicode_normalize(form) }
end
%i[unicode_normalize unicode_normalize! unicode_normalized? grapheme_clusters each_grapheme_cluster].each do |name|
  try("#{name} arity") { String.instance_method(name).arity }
  try("#{name} of three") { "a".dup.public_send(name, :nfc, :nfd, :nfkc) }
end

# In place, and frozen.
string = "e\u0301"
try("in place") { [string.unicode_normalize!.equal?(string), string] }
try("in place unchanged") { [string.unicode_normalize!.equal?(string), string] }
try("frozen") { "e\u0301".freeze.unicode_normalize! }
try("frozen unchanged") { "a".freeze.unicode_normalize! }
try("frozen read") { "e\u0301".freeze.unicode_normalize.frozen? }
try("frozen bad form") { "a".freeze.unicode_normalize!(:nope) }
try("in place UTF-16LE") { "e\u0301".encode("UTF-16LE").unicode_normalize! }

# A subclass's instance.
text = Text.new("e\u0301x\r\n")
try("subclass") { [text.unicode_normalize.class, text.grapheme_clusters.map(&:class)] }
try("subclass in place") { [text.dup.unicode_normalize!.class, text.dup.unicode_normalize!] }
try("subclass us-ascii") { Text.new("a".dup.force_encoding("US-ASCII")).unicode_normalize.class }

# Clusters.
CLUSTERS = {
  "marks" => "e\u0301x\r\n\n\r", "flags" => "\u{1f1e6}\u{1f1e7}\u{1f1e8}",
  "family" => "\u{1f468}\u200d\u{1f469}\u200d\u{1f467}!", "hangul" => "\u1112\u1161\u11ab\ud55c\u11ab",
  "tone" => "\u{1f44d}\u{1f3fd}", "conjunct" => "\u0915\u094d\u0937\u093f", "prepend" => "\u0600\u0031\u0600\r\u0301",
  "empty" => "", "leading" => "\u0301a"
}.freeze
CLUSTERS.each do |name, sample|
  %w[UTF-8 UTF-16LE UTF-16BE UTF-32LE UTF-32BE CESU-8 GB18030].each do |encoding|
    try("#{name} #{encoding}") { encode(sample, encoding).grapheme_clusters }
    try("#{name} #{encoding} size") { encode(sample, encoding).each_grapheme_cluster.size }
  end
end
BROKEN = ["a\xc3", "\xff", "e\u0301\xcc\u0301x".b, "\r\xff\n", "a\xe0\xa0", "\x61\xed\xa9\x80", "\x00\xd8",
          "a\x00\x00\xd8b\x00", "\x00\x06\x00\xdca\x00", "\xdc\x00\x00a", "\x00\x00\x00a\x00\x00\x03\x01\x00\x00",
          "\x00\x06\x00\x00\x00\xd8\x00\x00a\x00\x00\x00", "\x00\x00\x11\x00\x01\x03\x00\x00"].map(&:b).freeze
Encoding.list.each do |encoding|
  try("clusters #{encoding}") do
    ["a\r\n\xcc\x81\x00\x00\x03\x01".b, *BROKEN].map { |bytes| bytes.dup.force_encoding(encoding).grapheme_clusters.map(&:bytesize).join(",") }.join(" ")
  end
end

string = "e\u0301x"
try("block") { [string.each_grapheme_cluster { |cluster| cluster << "!" }.equal?(string), string] }
try("clusters block") { [string.grapheme_clusters { |cluster| cluster }.equal?(string)] }
try("enumerator") { string.each_grapheme_cluster.with_index.map { |cluster, i| [i, cluster] } }
try("enumerator inspect") { string.each_grapheme_cluster.inspect.b }
try("frozen clusters") { string.dup.freeze.grapheme_clusters.map(&:frozen?) }
try("changed in the block") do
  changed = "abc".dup
  seen = []
  changed.each_grapheme_cluster { |cluster| seen << cluster; changed.replace("zzzzz") }
  [seen, changed]
end
