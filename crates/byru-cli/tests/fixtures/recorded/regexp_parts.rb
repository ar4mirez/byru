# Escapes that end in a part, comments, and sources in other encodings.
def shown(string) = string.b.inspect
def answer
  re = yield
  "#{re.encoding} fixed=#{re.fixed_encoding?} options=#{re.options} #{shown(re.source)}"
rescue SyntaxError, StandardError => e
  "#{e.class}: #{shown(e.message)}"
end
def in_enc(bytes, name) = bytes.dup.force_encoding(name)
# Prints the answers under `label`, each with what gives it.
def table(label, cases)
  puts label
  cases.group_by { |_, answer| answer }.each { |answer, same| puts "  #{answer}: #{same.map(&:first).join(", ")}" }
end
parts = {
  "backslash" => "\\", "\\x" => '\x', "\\xg" => '\xg', "\\xc3" => '\xc3', "\\xc3\\xa9" => '\xc3\xa9', "\\303\\251" => '\303\251',
  "\\xc3 é" => '\xc3é', "\\377" => '\377', "\\177" => '\177', "\\0" => '\0', "\\08" => '\08', "\\400" => '\400', "\\477" => '\477',
  "\\c" => '\c', "\\cA" => '\cA', "\\C-a" => '\C-a', "\\M-a" => '\M-a', "\\M-\\C-a" => '\M-\C-a', "\\C-" => '\C-', "\\M-" => '\M-', "\\c?" => '\c?', "\\c\\M-a" => '\c\M-a', "\\M-" + "é" => '\M-é',
  "\\u" => '\u', "\\u00" => '\u00', "\\u0041" => '\u0041', "\\u{}" => '\u{}', "\\u{41}" => '\u{41}', "\\u{e9}" => '\u{e9}', "\\u{110000}" => '\u{110000}', "\\ud800" => '\ud800', "\\u{41" => '\u{41', "\\u{zz}" => '\u{zz}', "\\u{0000041}" => '\u{0000041}',
  "\\é" => '\é', "\\\\xff" => '\\\\xff', "\\p" => '\p', "\\p{" => '\p{', "\\pa" => '\pa', "\\P{Alpha}" => '\P{Alpha}', "\\p{Nope}" => '\p{Nope}', "\\n" => '\n', "\\k<a>" => '(?<a>b)\k<a>', "\\xff\\u00e9" => '\xc3\xa9\u00e9',
  "[" => "[", "(" => "(", "comment é" => "(?#é)a", "(?x) é" => "(?x)a # é",
}
encodings = ["UTF-8", "BINARY", "US-ASCII", "EUC-JP", "Shift_JIS", "ISO-8859-1"]
shapes = {
  "/\#{x}/" => ->(x) { /#{x}/ },
  "/\#{x}/n" => ->(x) { /#{x}/n },
  "/\#{x}é/" => ->(x) { /#{x}é/ },
  "new(x)" => ->(x) { Regexp.new(x) },
  "new(x, 32)" => ->(x) { Regexp.new(x, 32) },
  "new(x, 16)" => ->(x) { Regexp.new(x, 16) },
}
# What the pattern compiler refuses with words of its own, or reads otherwise.
apart = /\A\\(4|c|C|M|u\z)/
high = ["\\xc3", "\\377", "\\é"]
shapes.each do |shape, block|
  encodings.each do |enc|
    cases = parts.reject { |name, _| shape.start_with?("new") && (name.match?(apart) || (high.include?(name) && enc != "UTF-8")) }
    table("#{shape} #{enc}", cases.map { |name, text| [name, answer { block.(in_enc(text, enc)) }] })
  end
end
# Literals in other source encodings.
x = "b"; u = "é"; b = "\xC3".b; e = in_enc("\xA4\xA2", "EUC-JP")
["UTF-8", "ASCII-8BIT", "US-ASCII", "EUC-JP", "ISO-8859-1"].each do |enc|
  ["/a\#{x}/", "/\#{u}/", "/\#{b}/", "/\#{e}/", "/\\xff\#{x}/n", "/\#{b}\\xA4\\xA2/e", "/\#{e}\\xA4\\xA2/e", "/\#{x}\\xA4\\xA2/e", "/\#{x}\\u00e9/u", "/\#{b}\\u00e9/", "/\#{e}\\p{Alpha}/"].each do |code|
    puts "#{enc} #{code}: #{answer { eval("# encoding: #{enc}\n#{code}".b, binding) }}"
  end
end
puts answer { eval("# encoding: EUC-JP\n/\xA4\xA2\#{x}/".b, binding) }
puts answer { eval("# encoding: EUC-JP\n/\xA4\xA2\#{e}/".b, binding) }
puts answer { eval("# encoding: EUC-JP\n/\xA4\xA2\#{u}/".b, binding) }
puts answer { eval("# encoding: ASCII-8BIT\n/\xA4\xA2\#{b}/".b, binding) }
puts answer { eval("# encoding: ASCII-8BIT\n/\xA4\xA2\#{u}/".b, binding) }
puts answer { eval("/é\#{x}/n", binding) }
puts answer { eval("/é\#{b}/u", binding) }
# A US-ASCII source, where an escaped byte past ASCII is BINARY.
A = eval("# encoding: US-ASCII\n/[\\xC2-\\xDF]/")
["/[\\xC2-\\xDF]/", "/\\xff\#{x}/", "/\#{x}\\xff/", "/\#{A}/", "/\#{x}\\xff\#{x}/o", "/\#{x}a\#{x}\\xff/", "/\\M-a/", "/\\u0041\\xff/", "/\#{x}\\u0041\\xff/", "/(?#\\xff)a/", "/# \\xff/x", "/\\\\xff\#{x}/", "/\\x41/", "/\\p{Alpha}/", "/\#{x}\\p{Alpha}/", "/\\xff\#{u}/", "/\\xff\#{x}\\u00e9/", "/\\xff/n", "/\\xc3\\xa9/u", "/\\xa4\\xa2/e"].each do |code|
  puts "US-ASCII #{code}: #{answer { eval("# encoding: US-ASCII\n#{code}", binding) }}"
end
puts answer { A.match?("é") }
# NOENCODING and FIXEDENCODING together, which is what a BINARY literal's options are.
["UTF-8", "BINARY", "US-ASCII", "EUC-JP"].each do |enc|
  ["b", '\xff', '\xa4\xa2', '\u00e9', '\p{Alpha}', "\xA4\xA2", "\xC3\xA9"].each do |text|
    puts "new(x, 48) #{enc} #{shown(text)}: #{answer { Regexp.new(in_enc(text, enc), 48) }}"
  end
end
p Regexp.new("b", 48).match?("b\xff".b), Regexp.new("b", A.options | 32).match?("b\xff".b)
# Each part is read under the literal's own `x`, where a comment's escapes are
# not. ruby ends a message with the pattern's modifiers, left out here.
users = 'a # C:\users'; hex = 'a # \x'; control = '\d+ # up to \c'
property = "a # \\p{L}\n"; byte = "a # \\xff\n".b; on = "(?x)a"
{
  "users x" => -> { /#{users}/x }, "hex x" => -> { /#{hex}/x }, "control x" => -> { /#{control}/x },
  "hex xn" => -> { /#{hex}/xn }, "hex xo" => -> { /#{hex}/xo }, "property, binary x" => -> { /#{property}#{/\xff/n}/x }, "byte é x" => -> { /#{byte}é/x },
  "users" => -> { /#{users}/ }, "hex" => -> { /#{hex}/ }, "byte é" => -> { /#{byte}é/ },
  "(?-x:hex) x" => -> { /(?-x:#{hex})/x }, "on, hex" => -> { /#{on}#{hex}/ },
}.each { |name, block| puts "#{name}: #{answer(&block).sub(%r{/[mixn]+"\z}, '/"')}" }
