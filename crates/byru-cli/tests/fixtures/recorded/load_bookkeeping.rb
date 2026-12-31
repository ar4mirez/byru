# What a program can see of the steps `require` and `load` take around each
# file: what is recorded, when, and what is left behind by a load that did not
# finish. Every part runs twice, in a directory with an ASCII name and in one
# without, since the VM takes the steps of the first kind itself (#131).
require "tmpdir"
require "fileutils"
require "stringio"

$base = File.realpath(Dir.mktmpdir("load-bookkeeping"))
at_exit { FileUtils.remove_entry($base) }
$VERBOSE = nil

def file(path, body = "")
  full = File.join($root, path)
  FileUtils.mkdir_p(File.dirname(full))
  File.write(full, body)
  full
end

def short(text) = text.to_s.gsub($root, "").gsub($base, "")

def ask(how, *args)
  __send__(how, *args)
rescue SystemExit, StandardError, LoadError, SyntaxError, NoMatchingPatternError => e
  [e.class, short(e.message).lines.first.to_s.chomp[0, 90]]
end

# The entries added since the last call, in their order, but for those of the
# standard library.
def added
  now = $LOADED_FEATURES.grep(/\A#{$base}|made/).map { |x| short(x) }
  was, $was = $was || [], now
  now - was
end

def show(label, *values) = puts("#{label}: #{values.map(&:inspect).join(" ")}")

def warnings(&block)
  # With an "é" in the path RubyGems' own `warn` raises on ruby.
  return block.call unless $root.ascii_only?
  begin
    old, $stderr = $stderr, StringIO.new
    verbose, $VERBOSE = $VERBOSE, true
    block.call
    short($stderr.string).scan(/loading in progress, circular require.*$/)
  ensure
    $stderr, $VERBOSE = old, verbose
  end
end

def unfinished
  puts "-- a load that does not finish"
  file("raises.rb", "$n += 1\nraise 'no' if $n < 3\n")
  $n = 0
  4.times { show "raises", ask(:require, "raises"), $n, added }
  file("throws.rb", "$n += 1\nthrow :out, :thrown if $n < 2\n")
  $n = 0
  3.times { show "throws", catch(:out) { require "throws" }, $n, added }
  file("exits.rb", "$n += 1\nexit(3) if $n < 2\n")
  $n = 0
  3.times { show "exits", ask(:require, "exits"), $n, added }
  file("broken.rb", "$n += 1\ndef (\n")
  show "syntax", ask(:require, "broken").first, added
  file("broken.rb", "$n += 1\n")
  show "syntax, mended", ask(:require, "broken"), added
  file("outer.rb", "require 'inner'\n$n += 1\nraise 'outer' if $n < 2\n")
  file("inner.rb", "$n += 0\n")
  $n = 0
  show "the inner one stays", ask(:require, "outer"), added
  show "the inner one stays", ask(:require, "outer"), added
  file("returns.rb", "$n = 9\nreturn\n$n = 10\n")
  show "returns", ask(:require, "returns"), $n, added
  file("killed.rb", "Thread.current[:in] = true\nsleep if $n == 0\n$n += 1\n")
  $n = 0
  thread = Thread.new { require "killed" }
  Thread.pass until thread[:in] && thread.stop?
  thread.kill.join
  $n = 1
  show "killed", ask(:require, "killed"), added
  file("interrupted.rb", "Thread.current[:in] = true\nsleep if $n == 0\n$n += 1\n")
  $n = 0
  thread = Thread.new { ask(:require, "interrupted") }
  Thread.pass until thread[:in] && thread.stop?
  thread.raise(ArgumentError, "stop")
  show "interrupted", thread.value, added
  $n = 1
  show "interrupted", ask(:require, "interrupted"), added
end

def circular
  puts "-- circular"
  file("own.rb", "$got = [require('own'), require_relative('own'), require(__FILE__)]\n")
  show "itself", warnings { show "itself", ask(:require, "own"), $got }, added
  file("one.rb", "$got << require('two')\n")
  file("two.rb", "$got << require('three')\n")
  file("three.rb", "$got << require('one')\n$got << $LOADED_FEATURES.grep(/one|two|three/).size\n")
  $got = []
  show "round", warnings { show "round", ask(:require, "one"), $got }, added
  file("again.rb", "$got << $n\n$n += 1\nload __FILE__ if $n < 3\n$got << require(__FILE__)\n")
  $got = []
  $n = 0
  show "load in require", ask(:require, "again"), $got, added
end

def features
  puts "-- $LOADED_FEATURES during a load"
  file("pushes.rb", "$LOADED_FEATURES << '/made/up.rb' << 'madeup.rb'\n")
  file("beside.rb")
  show "pushed", ask(:require, "pushes"), ask(:require, "madeup"), ask(:require, "/made/up"), added
  file("removes.rb", "$LOADED_FEATURES.delete_if { |x| x.end_with?('/beside.rb') }\n")
  show "removed", ask(:require, "beside"), ask(:require, "removes"), ask(:require, "beside"), added
  file("clears.rb", "$kept = $LOADED_FEATURES.dup\n$LOADED_FEATURES.clear\n")
  show "cleared", ask(:require, "clears"), $LOADED_FEATURES.map { |x| short(x) }
  $LOADED_FEATURES.replace($kept + $LOADED_FEATURES)
  show "put back", ask(:require, "beside"), ask(:require, "clears"), added
  file("swaps.rb", "$LOADED_FEATURES.map!(&:dup)\n$LOADED_FEATURES.reverse!\n")
  show "swapped", ask(:require, "swaps"), short($LOADED_FEATURES.last), ask(:require, "beside"), ask(:require, "swaps")
  $LOADED_FEATURES.reverse!
  file("itself.rb", "$LOADED_FEATURES << __FILE__\n$got = require('itself')\n")
  show "itself", ask(:require, "itself"), $got, $LOADED_FEATURES.count { |x| x.end_with?("/itself.rb") }
  show "frozen", $LOADED_FEATURES.last.frozen?, $LOADED_FEATURES.last.encoding
  added
  file("a/same.rb", "$got << :a\n")
  file("b/same.rb", "$got << :b\n")
  $got = []
  show "one name twice", ask(:require, "#$root/a/same"), ask(:require, "#$root/b/same.rb"), ask(:require, "#$root/b/same"),
    ask(:require, "#$root/a/same.rb"), $got, added
  file("same.rb", "$got << :c\n")
  show "a third", ask(:require, "same"), ask(:require, "same.rb"), $got, added
  $LOADED_FEATURES.delete("#$root/b/same.rb")
  show "one gone", ask(:require, "#$root/a/same"), ask(:require, "#$root/b/same"), ask(:require, "same"), $got
  file(".hidden.rb", "$got << :hidden\n")
  file("two.dots.rb", "$got << :dots\n")
  file("noext", "$got << :noext\n")
  $got = []
  show "names", ask(:require, "#$root/.hidden"), ask(:require, ".hidden"), ask(:require, "two.dots"), ask(:require, "two.dots.rb"),
    ask(:require, "noext").first, $got, added
end

def links
  puts "-- symlinks"
  file("real/lib.rb", "$got << __FILE__.delete_prefix($root)\nrequire_relative 'near'\n")
  file("real/near.rb", "$got << __FILE__.delete_prefix($root)\n")
  File.symlink("#$root/real", "#$root/linked")
  File.symlink("#$root/real/lib.rb", "#$root/alias.rb")
  $got = []
  show "first", ask(:require, "#$root/linked/lib"), added
  show "others", ask(:require, "#$root/real/lib"), ask(:require, "alias"), ask(:require, "#$root/linked/lib.rb"), ask(:require, "#$root/linked/near"), added
  show "ran", $got
  $LOADED_FEATURES.delete_if { |x| x.end_with?("/lib.rb") }
  show "removed", ask(:require, "alias"), ask(:require, "#$root/linked/lib"), $got, added
  file("moving/x.rb", "$got << :x\n")
  File.symlink("#$root/moving/x.rb", "#$root/loop.rb")
  file("moving/x.rb", "$got << require(%q(#$root/loop))\n")
  $got = []
  show "itself by another name", ask(:require, "#$root/moving/x"), $got.uniq, added
end

def tried
  yield
rescue LoadError, StandardError => e
  [e.class, short(e.message), e.respond_to?(:path) && e.path && [short(e.path), e.path.encoding]]
end

def relative
  puts "-- require_relative"
  $got = []
  file("rel/x.rb", "$got << __FILE__.delete_prefix($root) << __dir__.delete_prefix($root)\n")
  file("rel/deep/y.rb", <<~'RUBY')
    ["../x", "./../x.rb", "..//x", "../deep/../x", "../../rel/x", "z", "./z", "z.rb", "#{"../" * 60}nowhere",
     "", ".", "..", "nope", "../", "~z", "z/", "a b"].each do |name|
      $got << [name[-9..] || name, tried { require_relative(name) }]
    end
    $got << tried { require_relative("#{__dir__}/z") }
    $got << tried { require_relative(nil) } << tried { require_relative("z\0") } << tried { require_relative("z".encode("UTF-16LE")) }
    name = Object.new
    def name.to_path = "z"
    $got << require_relative(name)
    $got << tried { eval("require_relative 'z'") }
    $got << eval("require_relative 'z'", binding, __FILE__, 1)
    $got << [1].map { require_relative "z" } << method(:require_relative).call("z") << __send__(:require_relative, "z")
  RUBY
  file("rel/deep/z.rb", "$got << :z\n")
  file("rel/deep/~z.rb", "$got << :tilde\n")
  file("rel/deep/a b.rb", "$got << :space\n")
  show "from", ask(:require, "rel/deep/y")
  $got.each { |x| puts "  #{x.inspect}" }
  show "added", added
end

def autoloads
  puts "-- autoload"
  space = Module.new
  Object.const_set(:Space, space)
  file("au/plain.rb", "$got << [Space.autoload?(:Plain), Space.const_defined?(:Plain), Space.constants.sort]\nmodule Space; Plain = 1; end\n$got << [Space.autoload?(:Plain), Space.const_defined?(:Plain), Space::Plain]\n")
  space.autoload(:Plain, "au/plain")
  $got = []
  show "before", space.autoload?(:Plain), space.const_defined?(:Plain), space.constants
  show "reference", space::Plain, $got, added, space.autoload?(:Plain), space.constants
  $got = []
  file("au/required.rb", "$got << [Space.autoload?(:Required), Space.const_defined?(:Required)]\nmodule Space; Required = 2; end\n$got << [Space.autoload?(:Required), Space::Required]\n")
  space.autoload(:Required, "#$root/au/required.rb")
  show "required", ask(:require, "au/required"), $got, space.autoload?(:Required), space::Required, added
  file("au/missing.rb", "$got << :ran\n")
  space.autoload(:Missing, "au/missing")
  $got = []
  2.times { show "missing", ask(:eval, "Space::Missing").first, $got, space.autoload?(:Missing), space.const_defined?(:Missing), space.constants.sort }
  file("au/removed.rb", "module Space; Removed = 3; remove_const(:Removed); end\n")
  space.autoload(:Removed, "au/removed")
  show "removed", ask(:eval, "Space::Removed").first, space.autoload?(:Removed), added
  file("au/fails.rb", "module Space; Fails = 4; end\n$n += 1\nraise 'fails' if $n < 2\n")
  space.autoload(:Fails, "au/fails")
  $n = 0
  show "fails", ask(:eval, "Space::Fails"), space.autoload?(:Fails), space.const_defined?(:Fails), added
  show "fails", ask(:eval, "Space::Fails"), space.autoload?(:Fails), $n, added
  file("au/nest.rb", "module Space; class Nest; autoload :Egg, 'au/nest/egg'; $got << Egg; end; end\n")
  file("au/nest/egg.rb", "module Space; class Nest; class Egg; $got << Space.autoload?(:Nest) << Nest.autoload?(:Egg); end; end; end\n")
  space.autoload(:Nest, "au/nest")
  $got = []
  show "nested", space::Nest, $got, added
  file("au/pair.rb", "module Space; Left = 5; Right = 6; end\n")
  space.autoload(:Left, "au/pair")
  space.autoload(:Right, "au/pair")
  show "two of one file", space::Right, space.autoload?(:Left), space::Left, added
  40.times { |i| file("au/many#{i}.rb", "module Space; Many#{i} = #{i}; end\n"); space.autoload(:"Many#{i}", "au/many#{i}") }
  show "many", [7, 3, 39, 0, 21].map { |i| space.const_get("Many#{i}") }, 40.times.count { |i| space.autoload?(:"Many#{i}") }, added
  show "the rest", 40.times.sum { |i| space.const_get("Many#{i}") }, 40.times.count { |i| space.autoload?(:"Many#{i}") }, added.size
  file("au/late.rb", "module Space; autoload :Late, 'au/late'; $got << autoload?(:Late); Late = 7; end\n")
  $got = []
  show "registered by its own file", ask(:require, "au/late"), $got, space::Late, space.autoload?(:Late), added
  file("au/klass.rb", "module Space; class Klass; def hi = :hi; end; end\n")
  space.autoload(:Klass, "au/klass")
  space.module_eval("class Klass; def ho = :ho; end")
  show "reopened", space::Klass.new.hi, space::Klass.new.ho, added
  [["dot.so", "Dot"], ["b.c", "Bc"], ["#$root/au/abs", "Abs"], ["#$root/au/./odd", "Odd"], ["./rel", "Rel"], ["au//twice", "Twice"]].each do |name, const|
    space.autoload(const.to_sym, name)
    %w[dot b.c au/abs au/odd rel au/twice].each { |x| file("#{x}.rb", "") } if const == "Dot"
    file("#{File.basename(name).sub(/\.so$/, "")}.rb", "") if name.start_with?("./")
    path = file(name.start_with?("/") ? name.delete_prefix($root) + ".rb" : "#{name.delete_suffix(".so")}.rb", "$got << Space.autoload?(:#{const})\nmodule Space; #{const} = 1; end\n")
    $got = []
    show "named #{const}", Dir.chdir($root) { ask(:require, path) }, $got.map { |x| x && short(x) }, space.autoload?(const.to_sym).to_s.delete_prefix($root), Dir.chdir($root) { ask(:eval, "Space::#{const}").first(1) rescue 1 }, added
  end
  tag = File.basename($root).bytesize
  asked = 0
  odd = Object.new
  odd.define_singleton_method(:to_path) { asked += 1; $root }
  $LOAD_PATH.unshift(odd)
  3.times { |i| file("odd#{i}#{tag}.rb", "module Space; Odd#{i} = 1; end\n") }
  space.autoload(:Odd0, "odd0#{tag}")
  space.autoload(:Odd1, "odd1#{tag}")
  counts = [-> { require "odd2#{tag}" }, -> { space::Odd0 }, -> { require "odd1#{tag}" }, -> { require "odd1#{tag}" }, -> { space.autoload?(:Odd1) }].map { |what| asked = 0; what.call; asked }
  $LOAD_PATH.shift
  show "an odd entry is asked", counts, added
  inner = space.const_set(:Inner, Module.new)
  mixed = space.const_set(:Mixed, Module.new)
  before = space.const_set(:Before, Module.new)
  inner.include(mixed)
  inner.prepend(before)
  where = { Lex: space, Mix: mixed, Pre: before, Own: inner, Top: Object }
  where.each { |name, owner| file("au/w_#{name.downcase}.rb", "#{owner}::#{name} = :#{name.downcase}\n"); owner.autoload(name, "au/w_#{name.downcase}") }
  asks = { inner: -> (n) { inner.const_get(n) }, own: -> (n) { inner.const_get(n, false) }, path: -> (n) { Object.const_get("Space::Inner::#{n}") },
           scoped: -> (n) { eval("Space::Inner::#{n}") }, lexical: -> (n) { eval("module Space; module Inner; #{n}; end; end") } }
  asks.each { |how, ask| show how, where.keys.map { |n| ask.call(n) rescue $!.class }, added }
ensure
  Object.__send__(:remove_const, :Top) if Object.const_defined?(:Top, false)
  Object.__send__(:remove_const, :Space)
end

def loads
  puts "-- load"
  path = file("loaded.rb", "$got << [self.to_s, Module.nesting.size]\nWithin = 1\ndef within = :within\n")
  $got = []
  show "load", ask(:load, path), ask(:load, "loaded.rb"), Object.const_defined?(:Within), $got, added
  Object.__send__(:remove_const, :Within)
  wrapper = Module.new
  show "wrapped", ask(:load, path, true), Object.const_defined?(:Within), ask(:load, path, wrapper), wrapper.constants, wrapper.private_instance_methods, $got, added
  show "none", ask(:load, "nothing.rb"), ask(:load, "loaded")
  file("bad.rb", "raise 'bad'\n")
  2.times { show "raises", ask(:load, "bad.rb"), added }
  show "then required", ask(:require, "loaded"), added
end

def overridden
  puts "-- require redefined"
  file("over/a.rb", "$got << :a\nrequire 'over/b'\nrequire_relative 'c'\n")
  file("over/b.rb", "$got << :b\n")
  file("over/c.rb", "$got << :c\n")
  file("over/d.rb", "$got << :d\nOverD = 1\n")
  $got = []
  Kernel.module_eval do
    alias_method :first_require, :require
    define_method(:require) do |name|
      before = $LOADED_FEATURES.size
      done = first_require(name)
      $got << [short(name), done, short($LOADED_FEATURES.last), $LOADED_FEATURES.size - before]
      done
    end
    private :require
  end
  show "through it", ask(:require, "over/a"), ask(:require, "over/a"), $got, added
  $got = []
  Object.autoload(:OverD, "over/d")
  show "autoload", OverD, $got, added
ensure
  Kernel.module_eval { alias_method :require, :first_require; remove_method :first_require; private :require }
  Object.__send__(:remove_const, :OverD) if Object.const_defined?(:OverD)
end

def fibers
  puts "-- a Fiber in a load"
  file("fib.rb", "$got << :start\nFiber.yield(:middle)\n$got << :end\n")
  $got = []
  fiber = Fiber.new { require "fib" }
  file("meanwhile.rb", "$got << :meanwhile\n")
  show "yielded", fiber.resume, ask(:require, "meanwhile"), added
  show "finished", fiber.resume, ask(:require, "fib"), $got, added
end

def threads
  puts "-- threads"
  file("slow.rb", "$got << Thread.current[:id]\n$in = true\nThread.pass until $go\nraise 'first' if $fail && $got.size == 1\n")
  [false, true].each do |failing|
    $LOADED_FEATURES.delete("#$root/slow.rb")
    added
    $got, $in, $go, $fail = [], false, false, failing
    first = Thread.new { Thread.current[:id] = 1; ask(:require, "slow") }
    Thread.pass until $in
    others = [2, 3].map { |i| Thread.new { Thread.current[:id] = i; ask(:require, "slow") } }
    Thread.pass until others.all?(&:stop?)
    waited = added
    $go = true
    show failing ? "the first fails" : "all wait", first.value, others.map(&:value).sort_by(&:to_s), $got.size, waited, added
  end
  4.times { |i| file("free#{i}.rb", "Thread.pass\n$got << #{i}\n") }
  $got = []
  show "each its own", 4.times.map { |i| Thread.new { require "free#{i}" } }.map(&:value), $got.sort, added.sort
end

parts = %i[unfinished circular features links relative autoloads loads overridden fibers threads]
["plain", "d\u{e9}j\u{e0}"].each do |name|
  puts "== #{name}"
  $root = File.join($base, name)
  Dir.mkdir($root)
  $LOAD_PATH.unshift($root)
  added
  parts.each { |part| __send__(part) }
  $LOAD_PATH.shift
end

puts "-- core methods redefined"
$root = File.join($base, "plain")
$calls = []
[[Array, :size], [Hash, :[]=], [Binding, :source_location]].each_with_index do |(klass, name), i|
  path = file("counts#{i}.rb", "require_relative 'counted#{i}'\n")
  file("counted#{i}.rb")
  klass.class_eval <<~RUBY
    alias_method :first_one, :#{name}
    def #{name}(*args)
      $calls << :#{name} if $on
      first_one(*args)
    end
  RUBY
  $on = true
  done = Kernel.require(path)
  $on = false
  klass.class_eval("alias_method :#{name}, :first_one; remove_method :first_one")
  show "#{klass}##{name}", done, $calls
end

puts "-- a frozen list"
$root = File.join($base, "plain")
$got = []
last = file("last.rb", "$got << :last\n$LOADED_FEATURES.freeze\n")
show "frozen in the load", ask(:require, last), $got, $LOADED_FEATURES.include?(last)
show "and again", ask(:require, last), $got
