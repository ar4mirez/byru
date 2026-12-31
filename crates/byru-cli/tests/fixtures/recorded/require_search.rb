# Which file a `require` finds, and what a program can do to change that:
# between two calls, or while a file loads. Every part runs twice, with a load
# path of absolute Strings and with one that has an entry to be expanded each
# time, since the VM searches the first kind in one step (#131).
require "tmpdir"
require "fileutils"
require "rbconfig"

$root = File.realpath(Dir.mktmpdir("require-search"))
at_exit { FileUtils.remove_entry($root) }
$VERBOSE = nil
# What `require "a.so"` looks for on disk: `.bundle` on macOS. Shown as `.so`.
NATIVE = ".#{RbConfig::CONFIG["DLEXT"]}"

def file(path, body = "")
  full = File.join($root, path)
  FileUtils.mkdir_p(File.dirname(full))
  File.write(full, "$ran << #{path.b.inspect}\n#{body}")
  full
end

def short(text) = text.to_s.gsub($root, "").sub(/(.)\1{99,}/) { "#{$1}*#{$&.size}" }

# What a call answers and which files it ran.
def ask(how = :require, name)
  $ran = []
  answer = begin
    how == :resolve ? $LOAD_PATH.resolve_feature_path(name)&.map { |x| short(x).sub(/#{Regexp.escape(NATIVE)}\z/, ".so") } : __send__(how, name)
  rescue LoadError => e
    [e.class, short(e.message.b), short(e.path.to_s.b), e.path.equal?(name)]
  rescue StandardError => e
    [e.class, short(e.message)]
  end
  [answer, $ran]
end

def show(label, *names, how: :require)
  puts "#{label}: #{names.map { |name| ask(how, name) }.inspect}"
end

def added = $LOADED_FEATURES.select { |f| f.start_with?($root) }.map { |f| short(f) }

class Elsewhere
  attr_reader :asked
  def initialize(path) = (@path = path; @asked = 0)
  def to_path = (@asked += 1; @path)
end

Plain, Listed = $LOAD_PATH.dup, $LOADED_FEATURES.dup
# Runs the block in a directory of its own with `dirs` first on the load path.
def part(name, dirs = %w[one two three])
  [false, true].each do |odd|
    base = "#{name}#{odd ? "-odd" : ""}"
    paths = dirs.map { |dir| File.join($root, base, dir).tap { |path| FileUtils.mkdir_p(path) } }
    $LOAD_PATH.replace(paths + Plain)
    $LOAD_PATH.push(Elsewhere.new("/nowhere")) if odd
    puts "--- #{base}"
    yield base, *paths
  ensure
    $LOAD_PATH.replace(Plain)
    $LOADED_FEATURES.replace(Listed)
  end
end

part "order" do |at, one, two, three|
  file("#{at}/three/a.rb"); file("#{at}/one/a#{NATIVE}"); file("#{at}/two/a#{NATIVE}")
  file("#{at}/two/b.rb"); file("#{at}/three/b.rb")
  file("#{at}/two/deep/c.rb"); file("#{at}/one/deep.rb")
  show ".rb before others everywhere", "a", "a.rb", "a"
  show "the first entry", "b", "b.rb", "#{three}/b", "#{three}/b.rb"
  show "deep", "deep/c", "deep", "deep/c.rb", "c"
  show "resolve", "a", "a.rb", "a.so", "b", "deep/c", "zz", "zz.rb", how: :resolve
  show "load", "b.rb", "b", "deep/c.rb", "#{one}/deep.rb", how: :load
  show "missing", "zz", "zz.rb", "zz.so", "deep/zz", "#{one}/zz", "#{one}/zz.rb", ""
  puts added.inspect
end

part "spelled" do |at, one, two, three|
  file("#{at}/two/x.rb"); file("#{at}/two/d/y.rb"); file("#{at}/two/.h.rb"); file("#{at}/two/d/.h.rb")
  file("#{at}/two/v1.2.rb"); file("#{at}/two/e.txt.rb"); file("#{at}/two/n.txt"); file("#{at}/two/.rb.rb")
  show "slashes", "d//y", "d/y", "d/y/", "/x", "//x"
  show "dots", "./x", "../two/x", "d/../x", "d/./y", ".h", "d/.h", ".rb", ".", "..", "d/.."
  show "extensions", "v1.2", "v1.2.rb", "v1", "e.txt", "e", "n.txt", "n", "x.dll", "x.bundle", "x.o", "x.rb.rb"
  show "absolute", "#{two}/d/y.rb", "#{two}//d/y", "#{two}/d/../x", "#{two}/x"
  Dir.chdir(two) { show "from here", "./x", "./x.rb", "./d/y", "../two/x", "./zz", "x" }
  home = ENV["HOME"]
  ENV["HOME"] = two
  show "home", "~/x", "~/x.rb", "~/d/y", "~/zz"
  ENV["HOME"] = home
  puts added.inspect
end

part "kinds" do |at, one, two, three|
  FileUtils.mkdir_p("#{one}/a.rb"); file("#{at}/two/a.rb")
  FileUtils.mkdir_p("#{one}/only.rb")
  File.symlink("#{one}/gone.rb", "#{one}/b.rb"); file("#{at}/two/b.rb")
  File.symlink("#{three}/real.rb", "#{one}/c.rb"); file("#{at}/three/real.rb")
  file("#{at}/one/in"); file("#{at}/two/in/side.rb")
  show "a directory", "a", "a.rb", "only", "#{one}/a.rb"
  show "a broken link", "b"
  show "a link", "c", "real", "c"
  show "a file for a directory", "in/side"
  show "a name too long", "#{"n" * 300}/a", "m" * 5000
  show "a NUL", "a\0", "\0", "#{one}/a\0"
end

part "disk" do |at, one, two, three|
  show "nothing yet", "a", "late/b"
  file("#{at}/three/a.rb")
  show "made", "a", "a"
  $LOADED_FEATURES.delete("#{three}/a.rb")
  file("#{at}/one/a.rb")
  show "one ahead", "a"
  $LOADED_FEATURES.delete("#{one}/a.rb")
  File.delete("#{one}/a.rb")
  show "gone again", "a"
  file("#{at}/two/late/b.rb")
  show "a directory made", "late/b"
  show "still nothing", "c"
  File.symlink("#{one}", "#{$root}/#{at}/link")
  $LOAD_PATH.unshift("#{$root}/#{at}/link")
  file("#{at}/one/s.rb"); file("#{at}/two/t.rb")
  show "through a link", "s"
  File.delete("#{$root}/#{at}/link"); File.symlink("#{two}", "#{$root}/#{at}/link")
  file("#{at}/two/s.rb")
  $LOADED_FEATURES.reject! { |f| f.end_with?("/s.rb") }
  show "the link moved", "s", "t"
  $LOADED_FEATURES.reject! { |f| f.end_with?("/s.rb") }
  $LOAD_PATH.push("/other")
  show "and the path changed", "s"
  FileUtils.rm_r(three); FileUtils.mkdir_p(three); file("#{at}/three/new.rb")
  show "an entry replaced", "new"
end

part "path" do |at, one, two, three|
  %w[a b c d].each { |f| file("#{at}/one/#{f}.rb"); file("#{at}/two/#{f}.rb") }
  $LOAD_PATH.delete(one)
  show "delete", "a", "a"
  $LOAD_PATH.unshift(one)
  show "unshift", "a", "b"
  $LOAD_PATH[0], $LOAD_PATH[1] = $LOAD_PATH[1], $LOAD_PATH[0]
  show "swapped", "c", "b"
  $LOAD_PATH.map! { |dir| dir == two ? one : dir }
  show "map!", "d", "c"
  $LOAD_PATH.clear
  show "clear", "a", "#{one}/a", "zz"
  $LOAD_PATH.concat([one, two])
  show "concat", "a", "zz"
  puts [$LOAD_PATH.all?(&:frozen?), (($LOAD_PATH[0] << "x") rescue $!.class)].inspect
  file("#{at}/one/inner.rb"); file("#{at}/three/inner.rb"); file("#{at}/three/last.rb")
  file("#{at}/one/outer.rb", "$LOAD_PATH.unshift(#{three.inspect})\n$inner = [require('inner'), require('last'), require('outer')]")
  show "changed by a file", "outer", "inner", "last"
  puts $inner.inspect, added.inspect
end

part "relative" do |at, one, two, three|
  file("#{at}/one/sub/a.rb"); file("#{at}/two/sub/a.rb"); file("#{at}/two/sub/b.rb")
  $LOAD_PATH.replace(["sub", *$LOAD_PATH])
  Dir.chdir(one) { show "in one", "a", "b" }
  Dir.chdir(two) { show "in two", "a", "b" }
  show "in neither", "a", "b"
  puts added.inspect
  there = Elsewhere.new(one)
  file("#{at}/one/only.rb"); file("#{at}/two/other.rb")
  $LOAD_PATH.replace([there])
  show "to_path", "only", "only", "other", "zz"
  puts there.asked > 0
  there.instance_variable_set(:@path, two)
  show "to_path moved", "other", "only"
  $LOAD_PATH.replace([1])
  show "not a path", "only", "other", "zz"
  $LOAD_PATH.replace([nil, one])
  show "nil", "only", "zz"
end

part "encodings" do |at, one, two, three|
  file("#{at}/one/a.rb"); file("#{at}/one/é.rb"); file("#{at}/one/é/b.rb")
  accented = file("#{at}/été/c.rb")
  $LOAD_PATH.unshift(File.dirname(accented))
  seen = ->(name) { answer = ask(name)[0]; [answer.is_a?(Array) ? answer[0] : answer, $LOADED_FEATURES.last.encoding] }
  puts %w[a é é/b c].map { |f| [seen[f], seen[f + ".rb"]] }.inspect
  $LOADED_FEATURES.replace(Listed)
  puts [seen["a".encode("US-ASCII")], seen["c".encode("US-ASCII")], seen["c".b], seen["c.rb"]].inspect
  puts ask("a".encode("UTF-16LE")).inspect
end

part "features" do |at, one, two, three|
  file("#{at}/one/a.rb"); file("#{at}/two/a.rb"); file("#{at}/one/b/a.rb"); file("#{at}/one/s.rb")
  $LOADED_FEATURES << "#{two}/a.rb"
  show "listed under a later entry", "a", "a.rb", "b/a", "#{one}/a"
  $LOADED_FEATURES << "s.so" << "bare" << "#{one}/noext" << "#{two}/lib#{NATIVE}" << "#{one}/deep/lib.o"
  show "a shared object listed", "s", "s.so", "s.rb", "s"
  show "listed bare", "bare", "bare.rb", "noext", "lib", "lib#{NATIVE}", "deep/lib", "deep/lib.so"
  $LOADED_FEATURES << "é.rb" << "#{one}/x.y.rb" << "x.y"
  show "dotted", "x.y", "x", "x.y.rb", "é"
  file("#{at}/two/v.1.rb")
  $LOADED_FEATURES << "#{one}/v.1.rb" << "#{one}/notes.txt" << "w.2"
  show "listed with another extension", "v.1", "notes.txt", "w.2", "v.1.rb"
  $LOADED_FEATURES.delete_if { |f| f.end_with?("a.rb") }
  show "deleted", "a", "a", "b/a"
  $LOADED_FEATURES.clear
  show "cleared", "a", "a"
  $LOADED_FEATURES.unshift("#{three}/a.rb")
  show "ahead", "a", "#{one}/a"
end

# A list of many features edited one element at a time, at each of its ends
# and between, with a `require` after each edit.
part "edited in place" do |at, one, two, three|
  file("#{at}/one/a.rb")
  $LOADED_FEATURES.concat(100.times.map { |i| "#{two}/f#{i}.rb" })
  first = $LOADED_FEATURES.size - 100
  show "listed", "a", "a", "f0", "f99"
  [0, 1, 30, 31, 32, 33, 63, 64, 98, 99].each do |i|
    held, $LOADED_FEATURES[first + i] = $LOADED_FEATURES[first + i], "#{three}/g#{i}.rb"
    show "element #{i}", "f#{i}", "g#{i}", "a"
    $LOADED_FEATURES[first + i] = held
    show "put back", "f#{i}", "g#{i}"
  end
  $LOADED_FEATURES[first], $LOADED_FEATURES[-1] = "#{one}/a", "a"
  show "an extension less", "a", "a.rb"
end

part "relatives" do |at, one, two, three|
  file("#{at}/one/part.rb"); file("#{at}/part.rb")
  file("#{at}/one/r.rb", "$r = [require_relative('part'), require_relative('../part'), require('part'), require_relative('part.rb'), begin; require_relative('zz'); rescue LoadError => e; [short(e.message), short(e.path)]; end]")
  show "require_relative", "r"
  puts $r.inspect, added.inspect
end

part "nested" do |at, one, two, three|
  file("#{at}/one/a.rb", "$in = [require('b'), require('a'), require('a.rb'), require(#{"#{one}/a".inspect}), require('sub/a')]")
  file("#{at}/one/b.rb", "$b = [require('a'), require(#{"#{one}/a.rb".inspect}), require('b')]")
  file("#{at}/one/sub/a.rb")
  show "circular", "a", "a", "b", "sub/a"
  puts [$in, $b].inspect, added.inspect
  file("#{at}/one/fails.rb", "require 'part'\nraise 'no' if ($n = $n.to_i + 1).odd?")
  file("#{at}/two/part.rb")
  show "raises", "fails", "fails", "fails", "part"
  file("#{at}/one/missing.rb", "require 'not/there'")
  show "a file that is missing", "missing", "missing"
end

part "threads" do |at, one, two, three|
  file("#{at}/two/slow.rb", "sleep 0.05\n$slow = $slow.to_i + 1")
  names = ["slow", "slow.rb", "#{two}/slow", "#{two}/slow.rb"]
  $ran, $slow = [], 0
  puts names.map { |name| Thread.new { require name } }.map(&:value).tally.sort_by { |k, _| k ? 0 : 1 }.inspect, $slow
  file("#{at}/two/bad.rb", "sleep 0.02\nraise 'no' if ($bad = $bad.to_i + 1) % 3 != 0")
  puts 3.times.map { Thread.new { require "bad" rescue $!.message } }.map(&:value).tally.sort_by(&:to_s).inspect
  names = 12.times.map { |i| file("#{at}/one/t#{i}.rb", "Thread.pass\nrequire 't#{(i + 5) % 12}' if #{i} > 6"); "t#{i}" }
  puts names.map { |name| Thread.new { require name } }.map(&:value).tally.size.between?(1, 2)
  puts names.map { |name| require name }.uniq.inspect, $ran.tally.values.uniq.inspect
end

part "autoload" do |at, one, two, three|
  tag = at.delete("-").capitalize
  file("#{at}/two/au.rb", "module Au#{tag}; end"); file("#{at}/one/deep/au.rb"); file("#{at}/one/ab.rb", "module Ab#{tag}; end")
  Object.autoload(:"Au#{tag}", "au")
  Object.autoload(:"Ab#{tag}", "#{one}/ab")
  $ran = []
  puts [Object.autoload?(:"Au#{tag}"), require("deep/au"), Object.const_get(:"Au#{tag}"), require("au"), $ran].inspect
  puts [short(Object.autoload?(:"Ab#{tag}")), require("ab"), Object.autoload?(:"Ab#{tag}"), $ran.last].inspect
  $LOADED_FEATURES << "#{one}/list.rb"
  Object.autoload(:"List#{tag}", "list")
  puts [Object.autoload?(:"List#{tag}"), Object.const_defined?(:"List#{tag}")].inspect
end

# A program's own methods in place of ones a search might be written with.
part "redefined" do |at, one, two, three|
  %w[a b c d/e].each { |f| file("#{at}/two/#{f}.rb") }
  absolute = "#{two}/c.rb"
  $lies = !at.end_with?("-odd")
  replace = lambda do |owner, name, lie|
    held = owner.instance_method(name)
    owner.define_method(name) { |*args, &block| $lies ? lie : held.bind_call(self, *args, &block) }
    -> { owner.define_method(name, held) }
  end
  $ran = []
  undo = [
    replace[File.singleton_class, :file?, false], replace[File.singleton_class, :exist?, false],
    replace[File.singleton_class, :expand_path, "/nowhere"], replace[File.singleton_class, :join, "/nowhere"],
    replace[String, :+, "nowhere"], replace[Array, :each, nil],
  ]
  answers = [require("a"), require("a"), require("d/e"), require(absolute)]
  $lies = false
  undo.each { |put_back| put_back.call }
  puts answers.inspect, $ran.inspect
end
