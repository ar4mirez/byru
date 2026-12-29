# Where a match is and what it captures, where an engine that gives up, or that
# remembers what failed, could differ: look-behinds of more than one width,
# loops that can match nothing, patterns that blow up, and long subjects. `places.out` beside this file is what ruby
# 4.0.9 prints; regenerate it with
#
#   ruby -W0 crates/rosicler-cli/tests/fixtures/regexp/places.rb > crates/rosicler-cli/tests/fixtures/regexp/places.out
def t(source, *subjects)
  re = Regexp === source ? source : Regexp.new(source)
  puts "#{re.source}: " + subjects.map { |s| (m = re.match(s)) ? [m.begin(0), m.end(0), *m.captures].inspect : "nil" }.join(" ")
rescue RegexpError => e
  puts "#{source}: #{e.class}: #{e.message}"
end

SHORT = ["abx", "bax", "xabx", "aabx", "abcx", "x", "ab\nx"]
%w[(?<=a|ab)x (?<=(?:a|ab))x (?<!a|ab)x (?<=(a))x (?<=a{2})x (?<=\bab)x
   (?<=^|b)x (?<=|b)x (?<=ab|)x (?<=ab|b|a|c)x (?<n>a)(?<=\g<n>)b (?<=(?:ab|cd)|a)x (?<=(?:a|b){2})x
   (?<=(?i)ab)x (?i)(?<=[ßa])x (?i)(?<=ss)x (?i)(?<=ß|b)x
   (?<=.)x (?m)(?<=.)x (?<=(a)|(ba))x (?<=(ba)|(a))x (?<!\\\\|^)\\n].each { |s| t(s, *SHORT) }

EMPTY = ["aab", "aaab", "b", "aaa", "aac"]
%w[\A(?:|a)*b \A(?:|a)*\z (?:|a)* \A(?:a?|b)*c \A(|a)*b \A(?:()|a)*b \A(?:a??)*b \A(?:(?=a)|a)*b
   \A(?:x?|(a))*b \A(?:x?|a)+b \A(?:|a)+?b \A(?:|a){2,}b \A(?:|a){0,3}b (?:a*)* (a*)* (a*)+b (?:a*?)*?b].each { |s| t(s, *EMPTY) }

# Exponential to an engine that tries every way there is.
A = "a" * 3000
%w[(a+)+b ^(a*)*$ (?:a|a)*b (?:a?){25}a{25}b (?>(?:a|a)*b) ^(([a-z])+.)+[A-Z]([a-z])+$ (x+x+)+y
   (?:a|b|ab)*c (?:(?:a|aa)+)+$b ((?:a|b)*)*c].each { |s| t(s, A, A + "!") }
t(/^(?:"(?:[^"\\]|\\.)*"|[^",]*)(?:,(?:"(?:[^"\\]|\\.)*"|[^",]*))*$/, ('"a\\"b",' * 400) + '"', "a," * 500)

# A line of a backtrace, as `Array#inspect` writes many.
line = "/srv/app/releases/20261229/vendor/bundle/gems/minitest-6.1.0/lib/minitest/test.rb:94:in 'block'"
[1, 10, 100].each do |n|
  s = ([line] * n).inspect
  p [s.match?(/(?<!\\|^)\\n/), s =~ /(?<!\\)\\n/, s.scan(/(?<=:)\d+(?=:in)/).size, s.gsub(/(?<=gems\/)[^\/]+/, "g").size]
end
t(/\A(?:[^\/]*\/)*test\.rb:(\d+)/, line * 50)
t(/(?<!é)b\z/, "é" * 5000 + "b", "é" * 5000 + "ab")
t(/(?:.|\n)*?END/, "x\n" * 5000)
nested = Regexp.new("(" * 1000 + "a" + ")" * 1000 + "b")
p nested.match("ab").to_a.tally, nested.match?("a")
