# A thread that refers to an autoload while another one loads its file only
# waits: the thread running the file reads and defines the constant as its own.
# The autoload is registered before the load, or by a parent the file requires.
# Every case has a time limit, since what it guards against is a deadlock.
require "tmpdir"
require "timeout"
$stdout.sync = true
Thread.report_on_exception = false
D = File.realpath(Dir.mktmpdir)
$:.unshift(D)
$i = 0
def answer = (begin; yield; rescue Exception => e; e.class; end)
def st(c) = [M.autoload?(c), M.const_defined?(c), M.constants.include?(c), M.const_source_location(c)&.size]
WAIT = {
  "M::X" => ->(c) { eval("M::#{c}").name },
  "const_get" => ->(c) { M.const_get(c).name },
  "class" => ->(c) { eval("class M::#{c}; self; end").name },
}
def try(label, waits, after: "M::NAME.name", raises: 0, live: false, before: false, by: nil, own: "M::NAME = Class.new")
  Object.send(:remove_const, :M) if Object.const_defined?(:M)
  Object.const_set(:M, Module.new)
  n = "w#{$i += 1}"; c = n.capitalize.to_sym
  $go = Queue.new; $on = Queue.new; $in = []; $runs = 0
  File.write("#{D}/#{n}_parent.rb", "module M; autoload :#{c}, '#{n}'; end")
  File.write("#{D}/#{n}.rb", <<~RUBY.gsub("NAME", c.to_s))
    $runs += 1
    #{"require '#{n}_parent'" unless before}
    if $runs == 1 then $go << 1; $on.pop; #{"$in << M.autoload?(:NAME)" unless before} end
    #{own}
    $in << (#{after})
    raise "x" if $runs <= #{raises}
  RUBY
  require "#{n}_parent" if before
  other = live && Thread.new { loop { sleep 0.01 } }
  got = answer do
    Timeout.timeout(10) do
      loader = Thread.new { answer { by ? WAIT[by][c] : require(n) } }
      $go.pop
      waiters = waits.map { |w| Thread.new { answer { WAIT[w][c] } } }
      sleep 0.01 until waiters.all? { |t| t.status == "sleep" }
      sleep 0.03
      here = st(c)
      $on << 1
      # Which waiter runs the file again is the scheduler's choice.
      [here, loader.value, waiters.map(&:value).sort_by(&:to_s)]
    end
  end
  other.kill if other
  puts "#{label}: #{[got, $in, $runs, st(c)].inspect}"
end
READ = {
  "M::X" => "M::NAME.name", "const_get" => "M.const_get(:NAME).name", "defined?" => "defined?(M::NAME)",
  "const_source_location" => "M.const_source_location(:NAME).last", "autoload?" => "M.autoload?(:NAME)",
  "const_defined?" => "M.const_defined?(:NAME)", "class" => "class M::NAME; self; end.name", "lexical" => "module M; NAME; end.name",
}
puts "-- registered while loading"
READ.each { |r, after| WAIT.each_key { |w| try("#{r} read, #{w} waits", [w], after: after) } }
READ.each { |r, after| try("#{r} read, another thread live", ["M::X"], after: after, live: true) }
puts "-- and the load raises"
READ.each { |r, after| [false, true].each { |live| try("#{r} read#{", another thread live" if live}", ["M::X"], after: after, raises: 1, live: live) } }
WAIT.each_key { |w| try("raises for #{w} too", [w], raises: 2) }
try("three wait", WAIT.keys)
try("three wait, raises", WAIT.keys, raises: 1, live: true)
try("three wait, raises twice", WAIT.keys, raises: 2, live: true)
try("defines nothing", ["M::X"], own: "nil", after: "1")
puts "-- registered before"
WAIT.each_key do |w|
  try("reference loads, #{w} waits", [w], before: true, by: "M::X", live: true)
  try("reference raises, #{w} waits", [w], before: true, by: "M::X", raises: 1, live: true)
  try("require loads, #{w} waits", [w], before: true, live: true)
  try("class loads, #{w} waits", [w], before: true, by: "class", own: "class M::NAME; end", live: true)
end
try("three wait, reference raises twice", WAIT.keys, before: true, by: "M::X", raises: 2, live: true)
