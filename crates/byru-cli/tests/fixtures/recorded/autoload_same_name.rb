# A file required inside the load of another of the same base name. It is only
# a plain `require`, though a reference to an autoload is under way: what it
# assigns is a constant at once, and stays if the file raises. Every case has a
# time limit.
require "tmpdir"
require "timeout"
Thread.report_on_exception = false
$VERBOSE = false
D = File.realpath(Dir.mktmpdir)
at_exit { FileUtils.rm_rf(D) }
$:.unshift(D)
%w[m n sub].each { |name| Dir.mkdir("#{D}/#{name}") }
def answer = (begin; yield; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end)
def (Warning).warn(message, **) = ($warned |= message.scan(/already initialized constant \S+/))
def state(owner) = [owner.autoload?(:Base), owner.const_defined?(:Base), owner.constants.sort]
def start(spell, nested)
  %i[M N].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name); Object.const_set(name, Module.new) }
  $".delete_if { |path| path.start_with?(D) }
  $warned = []; $seen = []; $runs = 0
  File.write("#{D}/m/base.rb", <<~RUBY)
    $seen << answer { require "n/base" }
    $seen << state(N)
    M.const_set(:Base, Class.new { const_set(:OK, 1) })
  RUBY
  File.write("#{D}/n/base.rb", "$runs += 1\n#{nested}")
  M.autoload(:Base, spell["m/base"]); N.autoload(:Base, spell["n/base"])
end
def show(label, got) = puts("#{label}: #{[got, $seen, $warned, $runs, state(M), state(N)].inspect.gsub(D, "DIR")}")
SPELL = { "a/b" => ->(name) { name }, "absolute" => ->(name) { "#{D}/#{name}" }, "a/../b" => ->(name) { "#{D}/sub/../#{name}" } }
NESTED = {
  "finishes" => "N::Base = Class.new { const_set(:OK, 2) }",
  "raises" => "N::Base = Class.new { const_set(:OK, 2) }; raise 'x'",
  "opens a class" => "module N; class Base; OK = 2; end; end",
  "opens a class and raises" => "module N; class Base; OK = 2; end; end; raise 'x'",
  "assigns twice" => "N::Base = Class.new; N::Base = Class.new { self::OK = 2 }; N.const_set(:Base, N::Base)",
  "assigns twice and raises" => "N::Base = Class.new; N::Base = Class.new { self::OK = 2 }; raise 'x'",
  "raises before it assigns" => "raise 'x' if $runs == 1; N::Base = Class.new { const_set(:OK, 2) }",
  "defines nothing" => "",
}
READ = { "M::Base" => -> { M::Base::OK }, "const_get" => -> { M.const_get(:Base)::OK }, "class" => -> { eval("class M::Base; self; end")::OK } }
SPELL.each do |spelled, spell|
  NESTED.each do |does, nested|
    # CRuby itself does not define a class opened in a file so spelled.
    next if spelled == "a/../b" && nested.include?("class Base")
    READ.each do |by, read|
      start(spell, nested)
      got = [answer(&read), answer { N::Base::OK }, answer { N::Base::OK }]
      show("#{spelled}, #{by}, nested #{does}", got)
    end
  end
end
puts "-- the nested one is referred to as well"
NESTED.each do |does, nested|
  start(SPELL["a/b"], nested)
  File.write("#{D}/m/base.rb", "$seen << answer { N::Base::OK }; $seen << state(N); module M; class Base; OK = 1; end; end")
  show(does, [answer { M::Base::OK }, answer { N::Base::OK }])
end
puts "-- another thread waits for the nested one"
SPELL.each do |spelled, spell|
  { "finishes" => "", "raises" => "raise 'x' if $runs == 1", "raises twice" => "raise 'x'" }.each do |does, last|
    start(spell, "x = Class.new; x.const_set(:OK, 2); N.const_set(:Base, x) if $runs == 1; if $runs == 1 then $in << 1; $go.pop; end; #{last}")
    $in = Queue.new; $go = Queue.new
    got = answer do
      Timeout.timeout(10) do
        one = Thread.new { answer { M::Base::OK } }
        $in.pop
        two = Thread.new { answer { require spell["n/base"] } }
        sleep 0.01 until two.status == "sleep"
        sleep 0.03
        $go << 1
        [one.value, two.value]
      end
    end
    show("#{spelled}, #{does}, required", got)
    start(spell, "$in << 1 if $runs == 1; $go.pop if $runs == 1; N.const_set(:Base, Class.new { const_set(:OK, 2) }) if $runs == 1; #{last}")
    $in = Queue.new; $go = Queue.new
    got = answer do
      Timeout.timeout(10) do
        one = Thread.new { answer { M::Base::OK } }
        $in.pop
        two = Thread.new { answer { N::Base::OK } }
        sleep 0.01 until two.status == "sleep"
        sleep 0.03
        $go << 1
        [one.value, two.value]
      end
    end
    show("#{spelled}, #{does}, referred to", got)
  end
end
puts "-- the program's require asks for the file by another name"
module Kernel
  alias_method :original_require, :require
  def require(name) = original_require($program ? $program[name] : name)
end
%w[m/base ./m/base].each do |path|
  { "the same" => path, "its path" => "#{D}/m/base", "a longer way" => "#{D}/sub/../m/base", "with its extension" => "m/base.rb" }.each do |as, found|
    [false, true].each do |raises|
      start(SPELL["a/b"], "")
      Object.send(:remove_const, :M); Object.const_set(:M, Module.new)
      M.autoload(:Base, path); M.autoload(:Other, path)
      File.write("#{D}/m/base.rb", "$runs += 1; M.const_set(:Base, 1); M::Other = 2; #{"raise 'x'" if raises}")
      $program = Hash.new { |_, name| name }.merge!(path => found)
      got = Dir.chdir(D) { [answer { M::Base }, M.autoload?(:Base), M.autoload?(:Other), answer { M::Other }] }
      $program = nil
      show("#{path} as #{as}#{", raises" if raises}", got)
    end
  end
end
