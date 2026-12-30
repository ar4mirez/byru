# A thread that refers to an autoload while another one loads its file only
# waits: the thread running the file reads and defines the constant as its own.
# The autoload is registered before the load, or by a parent the file requires.
# The autoload may spell its path in any way `require` resolves.
# Every case has a time limit, since what it guards against is a deadlock.
require "tmpdir"
require "timeout"
$stdout.sync = true
Thread.report_on_exception = false
D = File.realpath(Dir.mktmpdir)
Dir.mkdir("#{D}/lib"); Dir.mkdir("#{D}/sub"); File.symlink("#{D}/lib", "#{D}/link")
ENV["HOME"] = "#{D}/lib"
$:.unshift("#{D}/link")
$i = 0
def answer = (begin; yield; rescue Exception => e; e.class; end)
def st(c) = [M.autoload?(c), M.const_defined?(c), M.constants.include?(c), M.const_source_location(c)&.size]
WAIT = {
  "M::X" => ->(c) { eval("M::#{c}").name },
  "const_get" => ->(c) { M.const_get(c).name },
  "class" => ->(c) { eval("class M::#{c}; self; end").name },
}
def try(label, waits, after: "M::NAME.name", raises: 0, live: false, before: false, by: nil, spell: nil, own: "M::NAME = Class.new")
  Object.send(:remove_const, :M) if Object.const_defined?(:M)
  Object.const_set(:M, Module.new)
  n = "w#{$i += 1}"; c = n.capitalize.to_sym
  $go = Queue.new; $on = Queue.new; $in = []; $runs = 0
  File.write("#{D}/lib/#{n}_parent.rb", "module M; autoload :#{c}, '#{spell ? spell[n] : n}'; end")
  File.write("#{D}/lib/#{n}.rb", <<~RUBY.gsub("NAME", c.to_s))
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
      sleep 0.01 until waiters.all? { |t| t.status == "sleep" || !t.alive? }
      sleep 0.03
      here = st(c)
      $on << 1
      # Which waiter runs the file again is the scheduler's choice.
      [here, loader.value, waiters.map(&:value).sort_by(&:to_s)]
    end
  end
  other.kill if other
  puts "#{label}: #{[got, $in, $runs, st(c)].inspect.gsub(D, "DIR")}"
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
puts "-- spelled another way"
SPELL = {
  "a/../b" => ->(n) { "#{D}/sub/../lib/#{n}" }, "a/../b.rb" => ->(n) { "#{D}/sub/../lib/#{n}.rb" }, "a//b" => ->(n) { "#{D}//lib/#{n}" },
  "~/b" => ->(n) { "~/#{n}" }, "a/../b on the load path" => ->(n) { "sub/../#{n}" }, "a symbolic link" => ->(n) { "#{D}/link/#{n}" },
  "its real path" => ->(n) { "#{D}/lib/#{n}" },
}
Dir.mkdir("#{D}/lib/sub")
SPELL.each do |l, spell|
  [true, false].each do |before|
    w = "#{l}, registered #{before ? "before" : "while loading"}"
    WAIT.each_key { |k| try("#{w}, #{k} waits", [k], before: before, spell: spell) }
    try("#{w}, const_get read", ["M::X"], before: before, spell: spell, after: "M.const_get(:NAME).name", live: true)
    try("#{w}, const_source_location read", ["M::X"], before: before, spell: spell, after: "M.const_source_location(:NAME).last", live: true)
    # A known difference, whatever the spelling: where Byru sees that the file
    # a plain `require` loads is the autoload's, what the file assigned before
    # it raised answers the waiting thread, and CRuby runs the file again.
    next if before && l == "its real path"
    try("#{w}, raises", ["M::X"], before: before, spell: spell, raises: 1, live: true)
    try("#{w}, raises twice", ["M::X"], before: before, spell: spell, raises: 2)
    try("#{w}, three wait, raises", WAIT.keys, before: before, spell: spell, raises: 1, live: true)
  end
  try("#{l}, reference loads", ["M::X"], before: true, spell: spell, by: "M::X", live: true)
  try("#{l}, reference raises", ["M::X"], before: true, spell: spell, by: "M::X", raises: 1, live: true)
end
