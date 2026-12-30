# Autoloads of files written with `~`, through symlinks and a relative
# `$LOAD_PATH` entry; `$LOADED_FEATURES` edited; files that are missing, raise
# or define nothing; several constants on one file and one registered twice;
# `load`, a program's own `require`, threads and a Ractor.
require "tmpdir"
$stderr = $stdout
$stdout.sync = true
D = File.realpath(Dir.mktmpdir)
at_exit { FileUtils.rm_rf(D) }
ENV["HOME"] = "#{D}/b"
def show(l)
  a = begin; yield.inspect; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end
  puts "#{l}: #{a.gsub(D, "DIR").gsub(/0x\h+/, "XX")}"
end
%w[a b].each { |d| Dir.mkdir("#{D}/#{d}") }
File.symlink("#{D}/b", "#{D}/link")
$:.unshift("#{D}/a", "#{D}/b"); Dir.chdir("#{D}/b")
$i = 0
module N; end
def fresh; Object.send(:remove_const, :M) if defined?(M); Object.const_set(:M, Module.new { def self.const_added(n) = ($added << n; super) }); $runs = []; $added = []; end
def st(c, m = M) = [m.autoload?(c), m.const_defined?(c), m.constants.include?(c), m.const_source_location(c)&.size, $added.dup, $runs.dup]
def mk(body = nil, dir: "b", ext: ".rb")
  fresh; n = "p#{$i += 1}"; c = n.capitalize.to_sym
  File.write("#{D}/#{dir}/#{n}#{ext}", (body || "$runs << File.basename(__dir__); module M; class NAME; end; end").gsub("NAME", c.to_s)); [n, c]
end
def ref(c, m = M) = (begin; m.const_get(c).name; rescue NameError, LoadError => e; "#{e.class} #{e.message}"; end)

puts "-- forms, by reference and by require"
{ "~" => ->(n) { "~/#{n}" }, "~.rb" => ->(n) { "~/#{n}.rb" }, "link" => ->(n) { "#{D}/link/#{n}" }, "../b" => ->(n) { "../b/#{n}" }, "a//b" => ->(n) { "#{D}//b/#{n}" }, "." => ->(n) { "./#{n}.rb" } }.each do |l, f|
  %w[ref name same abs link].each do |how|
    # CRuby loads the file twice, or not to the end, when `$LOADED_FEATURES`
    # will not have it under the name the autoload gives.
    next if ["~", "~.rb", "a//b"].include?(l) && %w[ref link].include?(how)
    n, c = mk("$runs << File.basename(__dir__); $in = st(:NAME); module M; class NAME; end; end")
    $in = nil
    show("#{l}, #{how}") { M.autoload(c, f[n]); [st(c), how == "ref" ? ref(c) : require({ "name" => n, "same" => f[n], "abs" => "#{D}/b/#{n}", "link" => "#{D}/link/#{n}" }[how]), $in, st(c), ref(c), st(c)] }
  end
  n, c = mk
  require n; M.send(:remove_const, c)
  show("#{l}, loaded before") { M.autoload(c, f[n]); [st(c), ref(c), st(c), M.send(:remove_const, c)] }
end
puts "-- load path entry that is a symlink"
$:.unshift("#{D}/link"); $:.delete("#{D}/b")
%w[name abs link].each do |how|
  [->(n) { n }, ->(n) { "#{D}/b/#{n}" }, ->(n) { "#{D}/link/#{n}.rb" }].each_with_index do |f, k|
    n, c = mk("$runs << 1; $in = st(:NAME); module M; class NAME; end; end")
    g = { "name" => n, "abs" => "#{D}/b/#{n}", "link" => "#{D}/link/#{n}" }[how]
    show("form #{k}, #{how}") { M.autoload(c, f[n]); [require(g), $in, st(c), ref(c)] }
    n, c = mk
    g = { "name" => n, "abs" => "#{D}/b/#{n}", "link" => "#{D}/link/#{n}" }[how]
    show("form #{k}, loaded by #{how}") { require g; M.send(:remove_const, c); M.autoload(c, f[n]); [st(c), ref(c), st(c)] }
  end
end
$:.delete("#{D}/link"); $:.push("#{D}/b")
puts "-- a relative load path entry"
$:.unshift("."); n, c = mk
show("relative entry") { M.autoload(c, n); [st(c), require(n), st(c), ref(c)] }
n, c = mk; M.autoload(c, n); Dir.chdir(D)
show("moved away") { [st(c), ref(c), st(c)] }
Dir.chdir("#{D}/b"); $:.shift

puts "-- $LOADED_FEATURES"
%w[name name.rb abs].each do |form|
  f = { "name" => ->(n) { n }, "name.rb" => ->(n) { n + ".rb" }, "abs" => ->(n) { "#{D}/b/#{n}" } }[form]
  n, c = mk; M.autoload(c, f[n])
  show("#{form} pushed") { $" << "#{D}/b/#{n}.rb"; [M.autoload?(c), eval("defined?(M::#{c})"), st(c), ref(c), st(c)] }
  show("  then deleted") { $".delete("#{D}/b/#{n}.rb"); [st(c), ref(c), st(c)] }
  n, c = mk; require n; M.send(:remove_const, c); M.autoload(c, f[n])
  show("#{form} loaded, registered, deleted") { $".delete("#{D}/b/#{n}.rb"); [st(c), ref(c), st(c)] }
  n, c = mk("$runs << 1"); M.autoload(c, f[n])
  show("#{form} defines nothing") { [require(n), st(c), $".delete("#{D}/b/#{n}.rb") && st(c), ref(c), st(c)] }
  n, c = mk; $" << n
  show("#{form} bare entry") { M.autoload(c, f[n]); [st(c), ref(c)] }
  n, c = mk; $" << "#{n}.so"
  show("#{form} so entry") { M.autoload(c, f[n]); [st(c), ref(c)] }
  # Through the load path CRuby takes only the platform's own extension: `.so`
  # on Linux, `.bundle` on macOS.
  so = RbConfig::CONFIG["DLEXT"]
  n, c = mk; $" << "#{D}/a/#{n}.#{so}"
  show("#{form} so entry in a") { M.autoload(c, f[n]); [st(c), ref(c)] }
  show("  .so name") { fresh; M.autoload(c, "#{n}.#{so}"); [st(c), ref(c)] }
end
puts "-- missing"
fresh; show("missing") { M.autoload(:Zz1, "zz_missing"); [st(:Zz1), ref(:Zz1), st(:Zz1), M.send(:remove_const, :Zz1), st(:Zz1)] }
fresh; show("appears") { M.autoload(:Zz2, "zz2"); a = [st(:Zz2), ref(:Zz2)]; File.write("#{D}/a/zz2.rb", "$runs << 1; M::Zz2 = 4"); a + [M::Zz2, st(:Zz2)] }
fresh; show("directory") { M.autoload(:Zz3, "#{D}/a"); [st(:Zz3), ref(:Zz3)] }
puts "-- several"
n, c = mk("$runs << 1; $in = [st(:A1), st(:A2), st(:A3, N)]; module M; A1 = 1; A2 = 2; end; module N; A3 = 3; end")
fresh; $in = nil
show("three on one file") { M.autoload(:A1, n); M.autoload(:A2, "#{D}/b/#{n}.rb"); N.autoload(:A3, "./#{n}"); [M::A2, $in, st(:A1), st(:A3, N), N::A3] }
n, c = mk("$runs << 1; module M; B1 = 1; end")
show("one of two defined") { fresh; M.autoload(:B1, n); M.autoload(:B2, n); [M::B1, st(:B1), ref(:B2)] }
n, c = mk("$runs << :old; module M; NAME = 1; end"); o, = mk("$runs << :new; $in = st(:NAME)"); fresh
show("registered twice, old required") { M.autoload(c, n); M.autoload(c, o); [st(c), require(n), st(c), M.const_get(c), require(o)] }
n, c = mk("$runs << :old; $in = st(:NAME)"); o, = mk; File.write("#{D}/b/#{o}.rb", "$runs << :new; module M; #{c} = 2; end"); fresh
show("registered twice, old defines nothing") { M.autoload(c, n); M.autoload(c, o); [require(n), $in.map { |x| String === x ? x == o : x }, st(c).drop(1), M.const_get(c), st(c)] }
n, c = mk; show("registered twice, the same") { 3.times { M.autoload(c, n) }; [st(c), ref(c), st(c), M.send(:remove_const, c), M.autoload(c, n), st(c)] }
puts "-- load, raise, own require"
n, c = mk; show("load") { M.autoload(c, n); [load("#{D}/b/#{n}.rb"), st(c), ref(c), require(n), $runs] }
n, c = mk("$runs << 1; raise 'x' if $runs.size < 3; module M; NAME = 1; end")
show("raises twice") { M.autoload(c, n); [(M.const_get(c) rescue $!.message), st(c), (require(n) rescue $!.message), st(c), M.const_get(c), st(c)] }
n, c = mk("$runs << 1; M.autoload(:NAME, 'NAME'.downcase); $in = st(:NAME); raise 'x' if $runs.size < 2; module M; NAME = 1; end")
show("registers itself and raises") { [(require(n) rescue $!.message), $in, st(c), M.const_get(c), st(c)] }
n, c = mk("$runs << 1; require 'sNAME'; $in = [defined?(M::NAME), (M::NAME rescue $!.class)]; module M; class NAME; end; end")
File.write("#{D}/b/s#{c}.rb", "module M; autoload :#{c}, '#{n}'; end")
show("circular") { [require(n), $in, st(c), ref(c), M.send(:remove_const, c).class, st(c)] }
n, c = mk("$runs << 1; class M::NAME; end")
show("class definition in the file") { M.autoload(c, n); [require(n), st(c)] }
n, c = mk; show("class definition outside") { M.autoload(c, n); eval("class M::#{c}; self; end"); [st(c), require(n)] }
n, c = mk; require n; M.send(:remove_const, c)
show("class definition, loaded before") { M.autoload(c, n); eval("class M::#{c}; self; end"); [st(c), $runs] }
module Outer; end
n, c = mk("$runs << 1"); require n
show("outer constant past a loaded autoload") { Object.const_set(c, 7); Outer.autoload(c, n); [Outer.module_eval("module Outer; [#{c}, defined?(#{c})]; end"), Outer.autoload?(c), Outer.constants.sort] }
n, c = mk("$runs << 1"); show("the same, pushed later") { Object.const_set(c, 8); Outer.autoload(c, n); $" << "#{D}/b/#{n}.rb"; [eval("module Outer; [#{c}, #{c}]; end"), (Outer.const_get(c, false) rescue $!.class)] }
n, c = mk; m = Module.new; m.autoload(c, n); m.freeze
show("frozen") { [m.autoload?(c), m.const_defined?(c), $" << "#{D}/b/#{n}.rb" && m.autoload?(c)] }
module Kernel
  alias_method :orig, :require
  def require(n) = ($asked << n.sub(D, "DIR"); orig(n))
  private :require
end
$asked = []; n, c = mk; show("own require") { M.autoload(c, n); [ref(c), $asked.size, $asked[0] == n, st(c)] }
$asked = []; n, c = mk; show("own require, abs") { M.autoload(c, "#{D}/b/#{n}.rb"); [ref(c), $asked, st(c)] }

puts "-- threads"
body = "$runs << 1; $go << 1; $on.pop; $in = st(:NAME); M.const_set(:NAME, Class.new)"
[["reference", ->(n, c) { M.const_get(c) }]].each do |l, first|
  $go = Queue.new; $on = Queue.new; n, c = mk(body); M.autoload(c, n)
  t = Thread.new { first[n, c] }; $go.pop
  r = nil; u = Thread.new { r = ref(c) }; sleep 0.02
  show("#{l} in a thread, seen here") { s = st(c); d = eval("defined?(M::#{c})"); w = u.status; $on << 1; t.join; u.join; [s, d, w, r == "M::#{c}", $in, st(c)] }
end
$go = Queue.new; $on = Queue.new; n, c = mk(body); t = Thread.new { require n }; $go.pop
show("registered while another thread loads") { M.autoload(c, n); s = st(c); r = nil; u = Thread.new { r = ref(c) }; sleep 0.02; w = u.status; $on << 1; t.join; u.join; [s, w, r == "M::#{c}", $in, st(c)] }
n, c = mk("$runs << 1; sleep 0.01; module M; class NAME; end; end"); M.autoload(c, n)
show("ten threads") { [10.times.map { Thread.new { M.const_get(c).name } }.map(&:value).uniq.size, st(c)] }
puts "-- ractor"
Warning[:experimental] = false
module R; end
n, c = mk("module R; NAME = 1; end")
R.autoload(c, "#{D}/b/#{n}.rb")
show("registered in main") { Ractor.new(c) { |x| [R.autoload?(x).class, R.const_defined?(x), R.constants.size, defined?(R::Nope)] }.value }
show("a module of its own") { Ractor.new { own = Module.new; own.autoload(:Q, "zz_missing"); own.autoload(:Q, "zz_other"); [own.autoload?(:Q), own.const_defined?(:Q), own.constants, own.send(:remove_const, :Q), own.autoload?(:Q), own.constants] }.value }
show("loaded, then read there") { R.const_get(c); Ractor.new(c) { |x| [R.autoload?(x), R.const_get(x)] }.value }
puts "-- a copy of the module"
%i[dup clone].each do |how|
  { "remove_const" => ->(d, c, n) { d.send(:remove_const, c) }, "registered again" => ->(d, c, n) { d.autoload(c, "zz_other") }, "removed, registered again" => ->(d, c, n) { d.send(:remove_const, c); d.autoload(c, "zz_other") }, "the same again" => ->(d, c, n) { d.autoload(c, n) }, "removed from the original" => ->(d, c, n) { M.send(:remove_const, c) } }.each do |l, act|
    n, c = mk; M.autoload(c, n); act[M.send(how), c, n]
    # A copy shares its autoloads with the module, so another path given to the
    # one is the other's as well, where CRuby drops the other's.
    show("#{how}, #{l}, file required") { [require(n), ref(c), $runs] } unless l.end_with?("registered again")
    n, c = mk; Dir.mkdir("#{D}/a/#{n}"); File.write("#{D}/a/#{n}/#{n}.rb", "$runs << :unrelated"); M.autoload(c, n)
    act[M.send(how), c, n]
    show("#{how}, #{l}, another of its name required") { [require("#{D}/a/#{n}/#{n}"), $runs] }
  end
end
puts "-- read before anything asks"
{ "failed" => ->(n) { (require n) rescue $!.message }, "pushed" => ->(n) { $" << "#{D}/b/#{n}.rb"; :pushed } }.each do |l, act|
  own = l == "failed"
  body = "$runs << 1; #{"M.autoload(:NAME, 'NAME'.downcase); " if own}raise 'x' if $runs.size < 2; module M; NAME = :inner; end"
  %w[name abs].each do |form|
    { "outer" => "module M; NAME; end", "path" => "M::NAME", "const_get" => "M.const_get(:NAME)", "class" => "class M::NAME; self; end", "outer defined?" => "module M; defined?(NAME); end", "defined?" => "defined?(M::NAME)" }.each do |r, read|
      next if r == "defined?" && !own
      n, c = mk(body); $runs << 0 unless own
      Object.const_set(c, :outer) if r.start_with?("outer")
      show("#{l}, #{form}, #{r}") do
        M.autoload(c, form == "abs" ? "#{D}/b/#{n}" : n) unless own
        [act[n], (eval(read.gsub("NAME", c.to_s)) rescue $!.class), $runs, M.autoload?(c)]
      end
    end
  end
end
