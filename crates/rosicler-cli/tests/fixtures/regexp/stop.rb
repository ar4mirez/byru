# What ends a match that would go on for ever, in every operation that makes
# one: a timeout, another thread and a signal. `stop.out` beside this file is what ruby
# 4.0.9 prints; regenerate it with
#
#   ruby -W0 crates/rosicler-cli/tests/fixtures/regexp/stop.rb > crates/rosicler-cli/tests/fixtures/regexp/stop.out
require "timeout"
SLOW = /\A(a+)+\1b/
S = "a" * 40
def t(name)
  from = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  r = begin; yield; rescue Exception => e; "#{e.class}: #{e.message}"; end
  took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - from
  puts "#{name}: #{r.inspect} #{took < 3 ? 'soon' : "late #{took}"}"
  $stdout.flush
end
forms = {
  "=~" => -> { SLOW =~ S }, "str=~" => -> { S =~ SLOW }, "match" => -> { SLOW.match(S) },
  "match?" => -> { SLOW.match?(S) }, "===" => -> { SLOW === S }, "when" => -> { case S when SLOW then 1 end },
  "scan" => -> { S.scan(SLOW) }, "gsub" => -> { S.gsub(SLOW, "x") }, "sub" => -> { S.sub(SLOW, "x") },
  "split" => -> { S.split(SLOW) }, "index" => -> { S.index(SLOW) }, "rindex" => -> { S.rindex(SLOW, 0) },
  "slice" => -> { S[SLOW] }, "start_with?" => -> { S.start_with?(SLOW) },
}
forms.each { |n, f| t("Timeout #{n}") { Timeout.timeout(0.05) { f.call } } }
Regexp.timeout = 0.05
forms.each { |n, f| t("Regexp.timeout #{n}", &f) }
Regexp.timeout = nil
t("raise") { th = Thread.new { Thread.current.report_on_exception = false; SLOW =~ S }; sleep 0.05; th.raise("stop"); th.value }
t("kill") { th = Thread.new { SLOW =~ S }; sleep 0.05; th.kill; th.value }
t("others run") { th = Thread.new { SLOW =~ S }; n = 0; 5.times { sleep 0.02; n += 1 }; th.kill; th.join; n }
trap("INT") { raise Interrupt, "int" }
t("signal") { pid = fork { sleep 0.2; Process.kill(:INT, Process.ppid); exit! }; begin; SLOW =~ S; ensure; Process.wait(pid); end }
$hits = 0
trap("USR1") { $hits += 1 }
t("handler returns") do
  pid = fork { 5.times { sleep 0.06; Process.kill(:USR1, Process.ppid) }; exit! }
  r = /\A(a+)+\1b/ =~ "a" * 20
  Process.wait(pid)
  sleep 0.01
  [r, $hits > 0]
end
"zab" =~ /a/
x = "aab".match(/a(b)/) { |m| [m[1], $~.begin(0)] }
p x, $~[0], [1, 2].each { "ab".match(/b/) { |m| break m.begin(0) } }

# a match made again after a handler returned answers as an uninterrupted one
trap("USR1") { "zz" =~ /z/ }
me = $$
pid = fork { 60.times { sleep 0.02; Process.kill(:USR1, me) rescue break } }
n = 19
s = "a" * n
r = /(?<x>a+)+\k<x>c|(?<y>b)/
t = s + "b"
p(r =~ t, $~[:y], $~.begin(0))
p t.match(r) { |m| m[:y] * 2 }
p [1].each { t.match(r) { |m| break m.end(0) } }
p t.scan(r), t.sub(r, "<\\k<y>>") == s + "<b>"
p t.gsub(r) { $~[:y].upcase } == s + "B"
p t.index(r), $~[0], t.match?(r), (case t when r then $~[:y] end)
Process.kill(:KILL, pid); Process.wait pid
