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
# many matches in a row, none of them long, which take far longer than `t` allows
medium = "a" * 18
many = (medium + "b") * 1000
t("Timeout many scan") { Timeout.timeout(0.05) { many.scan(/(?:(a+)+\1d|b)/) } }
t("Timeout many gsub") { Timeout.timeout(0.05) { many.gsub(/(?:(a+)+\1d|b)/, "x") } }
t("Timeout many split") { Timeout.timeout(0.05) { many.split(/(?:(a+)+\1d|b)/) } }
t("Timeout many grep") { Timeout.timeout(0.05) { ([medium] * 1000).grep(/(a+)+\1d/) } }
# a String changed in place where the match has been already
s = "x" * 50 + "a" * 21 + "b" * 50
th = Thread.new { [/(a+)+\1d|b{50}/ =~ s, $~.class] }
sleep 0.01
s.setbyte(0, 121)
p th.value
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

# a match, and a walk over matches, that take longer than the time between two
# signals still end, with and without another thread. The signals stop after ten
# seconds by themselves, so one that only ends then says so.
trap("USR1") { $hits += 1 }
def under_signals
  me = $$
  pid = fork do
    1000.times { sleep 0.01; Process.kill(:USR1, me) }
    exit!
  end
  result = yield
  meanwhile = Process.wait(pid, Process::WNOHANG).nil?
  if meanwhile
    Process.kill(:KILL, pid)
    Process.wait(pid)
  end
  [result, meanwhile ? "while signals came" : "once they stopped"]
end
# `Timeout` left a thread here, and a child has only the one that forked.
$stdout.flush
alone = fork do
  walked = (("a" * 14 + "c") * 8 + "b") * 4
  p under_signals { /\A(a+)+\1c/ =~ "a" * 20 }
  p under_signals { walked.scan(/(?:(a+)+\1d|b)/).size }
  $stdout.flush
  exit!
end
Process.wait(alone)
other = Thread.new { sleep }
p under_signals { /\A(a+)+\1c/ =~ "a" * 21 }
p under_signals { ("a" * 21 + "b").gsub(/\A(a+)+\1c|b/) { "!" }.count("!") }
other.kill
other.join

# a match is not a wait: its thread runs, and an interrupt held until the thread
# waits is held until it does
matching = raised = false
log = []
th = Thread.new do
  Thread.current.report_on_exception = false
  Thread.handle_interrupt(RuntimeError => :on_blocking) do
    matching = true
    log << (/\A(a+)+\1c/ =~ "a" * 21)
    nil until raised
    log << :held
    sleep
    log << :never
  end
end
Thread.pass until matching
sleep 0.15
p th.status, th.stop?
th.raise("held")
raised = true
p((th.value rescue [$!.class, $!.message]), log)
