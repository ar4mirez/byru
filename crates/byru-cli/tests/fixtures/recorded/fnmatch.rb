# `File.fnmatch` with every flag: what matches, and what is refused.
N, P, D, C, X = File::FNM_NOESCAPE, File::FNM_PATHNAME, File::FNM_DOTMATCH, File::FNM_CASEFOLD, File::FNM_EXTGLOB

def ask(pattern, path, flags = 0)
  File.fnmatch(pattern, path, flags)
rescue Exception => e
  "#{e.class}: #{e.message}"
end

def table(title, patterns, paths, flags = [0])
  puts "== #{title}"
  patterns.each do |pattern|
    flags.each { |f| puts "#{pattern.inspect} #{f}: " + paths.map { |path| ask(pattern, path, f).to_s[0] }.join }
  end
end

ALL = (0..31).to_a
names = ["", "a", "b", "ab", "abc", "A", "B", ".", "..", ".a", "a.rb", "*", "a*", "\\", "\\a", "a\\", "[", "]", "[a]", "a]", "-", "!", "^", "{a,b}", "a,b", "{", "}"]
paths = ["a/b", "a/b/c", "a/.b/c", ".a/b", "a//b", "/a", "a/", "/", "//", "a/b.rb", "a/b/c.rb", "a/.b", "**/a", "a/c"]

table "stars and marks", ["", "*", "**", "?", "??", "a*", "*a", "*b*", "a*b*c", "?*", "*?", "*.rb", ".*", "*.*"], names, [0, D, P]
table "escapes", ["\\*", "\\a", "a\\", "\\\\", "\\", "\\[a]", "*\\", "a*\\b", "\\?", "\\\\a", "\\.a", "[\\]]", "[\\a-\\c]", "[a\\-c]"], names, [0, N]
table "brackets", ["[a]", "[ab]", "[a-c]", "[!a]", "[^a]", "[^a-b]", "[]", "[]a]", "[!]a]", "[a", "[a-", "[a-]", "[-a]", "[!", "[^", "[", "[a]]", "[c-a]", "[!-a]", "[a-c-e]", "[[]", "[*]", "[?]", "[.]a", "[a-c]*", "*[a-c]", "[a][b]"], names, [0, N, D]
table "case", ["A", "a", "[a]", "[ab]", "[a-b]", "[A-B]", "[^a]", "ab*", "*B", "[aB]"], names, [0, C]
table "braces", ["{a,b}", "{a,b", "a,b}", "{}", "{a}", "a{,b}", "{,.}a", "{a{b,},c}", "\\{a,b}", "{a\\,b}", "{a,b\\}", "{[ab],c}", "{{a,b},{A,B}}", "a{b,b{c}}", "}{a,b}", "{a,b}}"], names, [0, X, X | N]
table "directories", ["*", "*/*", "**/*", "**/b", "**/c", "a/**/c", "a/**/*.rb", "**/", "**", "a/**", "**/**/c", "a/*", "a?b", "a[/]b", "a[!x]b", "/*", "*/", "/", "**/.b", "a//b", "{a,b}/{b,c}"], paths, [0, P, P | D, P | X, P | X | D]

puts "== every flag"
[["{a,*}/[A-c]*\\", "a/b\\"], ["**/.{a,b}", "x/.B"], ["*\\/?", "a/b"], ["[!a]{b,}", "Xb"]].each { |pattern, path| puts ALL.map { |f| ask(pattern, path, f).to_s[0] }.join }

puts "== characters"
E = "\u00e9"; AA = "\u3042"
[["?", E], ["??", E], ["[#{E}]", E], ["[!#{E}]", E], ["[a-\u3042]", E], ["[\u00e0-\u00fc]", E], ["[\u00e0-\u00fc]", "a"], ["*#{AA}", "a#{E}#{AA}"], ["\\#{E}", E], ["\u00c9", E, C],
 ["[\u00c9]", E, C], ["[\u00c9a]", E, C], ["#{E}{a,#{AA}}", "#{E}#{AA}", X], ["**/#{AA}", "#{E}/#{AA}", P]].each { |args| puts "#{args.inspect} #{ask(*args)}" }

puts "== encodings"
sjis = "\x83\x5c".dup.force_encoding("Shift_JIS"); eucjp = "\xa4\xa2".dup.force_encoding("EUC-JP"); latin = "\xe9".dup.force_encoding("ISO-8859-1")
all = { "utf8" => E, "binary" => E.b, "sjis" => sjis, "eucjp" => eucjp, "latin" => latin, "ascii?" => "?".dup.force_encoding("US-ASCII"), "binary??" => "??".b, "utf8?" => "?", "[sjis]" => "[".dup.force_encoding("Shift_JIS") + sjis + "]", "broken" => "\xff", "short" => "\xe3\x81", "ascii bad" => "\xe9".dup.force_encoding("US-ASCII"), "empty" => "", "a" => "a" }
[0, X, C].each { |f| all.each { |name, pattern| puts "#{name} #{f}: " + all.values.map { |path| r = ask(pattern, path, f); String === r ? r[/invalid.*/].to_s + ";" : r.to_s[0] }.join } }

puts "== broken characters"
[["\xff", "\xff"], ["*\xff", "\xff"], ["?", "\xff"], ["[\xff]", "\xff"], ["[a-z]", "\xff"], ["[\xff-z]", "b"], ["[a\xffz]", "\xff"], ["[a]", "\xff", C], ["\xe3\x81", "\xe3\x81"], ["??", "\xe3\x81"], ["a*[b-c]", "a\xffb"]].each { |args| puts "#{args.map(&:inspect).join(" ")} #{ask(*args)}" }

puts "== arguments"
class ToPath; def to_path = "a.rb"; end
class ToStr; def to_str = "a.rb"; end
class Flag; def to_int = 0; end
puts ask("*.rb", ToPath.new), ask("*.rb", ToStr.new), ask(ToStr.new, "a.rb"), ask("*.rb", "a.rb", Flag.new), ask("*", nil), ask(nil, "a"), ask("*", 1), ask("*", "a", nil), ask("*", "a", "0"), ask("*", "a\0b"), ask("a\0*", "a")[/\A\w+/]
puts File.fnmatch?("a*", "ab")
pattern, path = "{a,b}*".freeze, "abc".freeze
puts File.fnmatch(pattern, path, X), pattern, path

puts "== many stars"
start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
puts ask("*a" * 60 + "b", "a" * 400), ask("**/a/" * 40 + "b", "a/" * 200 + "c", P), ask("*{a,b}" * 6 + "c", "ab" * 20, X), ask("[a-c]*" * 40 + "d", "abc" * 100)
puts Process.clock_gettime(Process::CLOCK_MONOTONIC) - start < 20

puts "== a program's own String methods"
class String
  %i[chars == upcase ord [] start_with? each_char size byteslice hash eql?].each { |name| define_method(name) { |*| raise "#{name} was called" } }
end
puts File.fnmatch("{a,b}[a-c]*\\d", "aBcd", C | X), File.fnmatch("**/*.rb", "a/b/c.rb", P)
