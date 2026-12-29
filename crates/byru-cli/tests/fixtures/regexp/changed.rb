# A String another thread changes while a long match on it runs. The match, and
# whatever a method makes of it, is of the text that was matched. The answers are
# in `tests/regexp.rs`, not recorded from ruby.
def text(long) = "x" * (98 - long) + "a" * long + "b" * 50
def beside(string, change)
  thread = Thread.new do
    Thread.current.report_on_exception = false
    yield string
  end
  sleep 0.01
  change.call(string)
  thread.value
end
B = /(a+)+\1d|b{50}/
clear = ->(s) { s.clear }
shorten = ->(s) { s.replace("z" * 60) }

m = beside(text(21), clear) { |s| B.match(s) }
p m.begin(0), m[0] == "b" * 50, m.pre_match == text(21)[0, 98], m.string == text(21)
p beside(text(20), clear) { |s| s[B] } == "b" * 50
p beside(text(20), shorten) { |s| s.split(B, -1) } == [text(20)[0, 98], ""]
back = "x" * 50 + "b" * 50 + "a" * 20
p beside(back.dup, clear) { |s| s.rpartition(B) } == ["x" * 50, "b" * 50, "a" * 20]

# What changes the String itself has nothing left to change where the match was.
# It is cleared before or after, as fast as the machine is, and is empty either way.
s = text(20)
beside(s, clear) { s.slice!(B) }
p s
s = text(20)
begin
  beside(s, clear) { s[B] = "Q" }
rescue IndexError
end
p s
