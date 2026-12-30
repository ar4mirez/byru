# What `require` answers from its index of `$LOADED_FEATURES`, for a program
# that changes that list, or `$LOAD_PATH`, between one `require` and the
# next. Every line is what ruby 4.0.10 prints.

require "tmpdir"

$dir = File.realpath(Dir.mktmpdir("byru-require-index"))
at_exit { FileUtils.remove_entry($dir) }

$ran = []
# A file of the program's: running it notes its name.
def file(path, body = "")
  full = File.join($dir, path)
  FileUtils.mkdir_p(File.dirname(full))
  File.write(full, "$ran << #{path.inspect}\n#{body}")
  full
end

# What a `require` answers, and what it ran.
def ask(name)
  $ran.clear
  answer = begin
    require name
  rescue LoadError, StandardError => e
    [e.class, e.message.sub($dir, "")]
  end
  [answer, $ran.dup]
end

def show(label, *names)
  puts "#{label}: #{names.map { |name| ask(name) }.inspect}"
end

def features = $LOADED_FEATURES.select { |f| f.start_with?($dir) }.map { |f| f.delete_prefix($dir + "/") }

%w[one/a.rb one/deep/er/a.rb one/b.rb one/dots.v1.rb one/dots.rb two/a.rb two/c.rb two/deep/b.rb].each { |f| file(f) }
one = File.join($dir, "one")
two = File.join($dir, "two")
$LOAD_PATH.unshift(one, two)

# --- Names ---
show "short", "a", "a", "a.rb"
show "several directories", "deep/er/a", "deep/er/a.rb", "er/a"
show "absolute", "#{one}/a", "#{one}/a.rb", "#{two}/a", "#{two}/a.rb", "#{two}/a"
show "dots", "dots", "dots.v1", "dots.v1.rb", "dots", "dots.v1"
show "explicit", "./nothing", "#{one}/../one/a.rb", "#{one}/./b"
show "same short name", "b", "deep/b", "deep/b.rb"
puts features.inspect

# --- Names that are not the path they lead to ---
%w[one/plain.rb one/.hidden.rb one/dir/.hidden.rb one/dir/in.rb one/dir/été.rb].each { |f| file(f) }
show "separators", "dir//in", "dir/in", "dir///in.rb", "dir/"
show "dots", "dir/../plain", "plain", "dir/./in", "dir/../dir/in"
show "hidden", ".hidden", ".hidden.rb", "dir/.hidden", "dir/.hidden.rb"
show "not ASCII", "dir/été", "dir/été.rb", "dir/été".b, "#{one}/dir/été"
show "unclean absolute", "#{one}//plain", "#{one}/dir/../plain.rb", "#{one}/plain/"
puts features.last(5).inspect

# --- `$LOADED_FEATURES` changed in place ---
$LOADED_FEATURES.push("#{two}/c.rb")
show "push", "c", "c.rb", "#{two}/c"
$LOADED_FEATURES.delete("#{two}/c.rb")
show "delete", "c", "c"
$LOADED_FEATURES.unshift("made/up.rb", "bare", "ext.so", "ext.o", "odd.txt")
show "unshift", "made/up", "made/up.rb", "bare", "ext", "ext.so", "ext.o", "odd", "odd.txt", "up"
kept = $LOADED_FEATURES.dup
$LOADED_FEATURES.clear
show "clear", "a", "b", "a"
$LOADED_FEATURES.replace(kept)
show "replace", "a", "b", "c", "bare"
at = $LOADED_FEATURES.index("#{one}/b.rb")
$LOADED_FEATURES[at] = "#{one}/other.rb"
show "store", "b", "b"
$LOADED_FEATURES.reject! { |f| f.end_with?("/b.rb") }
show "reject!", "b", "deep/b", "b"
$LOADED_FEATURES.reverse!
show "reverse!", "a", "b", "c", "dots", "dots.v1"
# The same length and the same last entry as before.
at = $LOADED_FEATURES.index("#{two}/c.rb")
$LOADED_FEATURES[at] = "#{two}/z.rb"
show "same length", "c", "z"

# --- An entry edited in place ---
name = +"edit/first.rb"
$LOADED_FEATURES << name
name.replace("edit/second.rb")
show "edited before", "edit/first", "edit/second"
name.replace("edit/third.rb")
show "edited after", "edit/second", "edit/third"
puts $LOADED_FEATURES.include?("edit/second.rb")
begin
  $LOADED_FEATURES[$LOADED_FEATURES.index("edit/second.rb")] << "x"
rescue => e
  puts e.class
end
file("one/frozen.rb")
require "frozen"
puts [$LOADED_FEATURES.last.frozen?, $LOADED_FEATURES.all?(&:frozen?)].inspect

# --- `$LOAD_PATH` changed ---
file("three/a.rb")
file("three/only.rb")
file("three/sub/a.rb")
three = File.join($dir, "three")
$LOAD_PATH.unshift(three)
show "ahead", "a", "only"
$LOAD_PATH.delete(one)
$LOAD_PATH.delete(two)
show "without one and two", "a", "b", "a"
$LOAD_PATH.replace([two, three] + $LOAD_PATH)
show "replaced", "a", "only", "c"
$LOAD_PATH[0] = File.join(three, "sub")
show "stored", "a", "a"
$LOAD_PATH[0] = one
show "back", "a", "deep/er/a"

# --- The same file by another name ---
File.symlink(three, File.join($dir, "link"))
File.symlink(File.join(three, "only.rb"), File.join(three, "alias.rb"))
show "symlinks", "#{$dir}/link/only", "alias", "alias", "#{$dir}/link/a.rb"
$LOADED_FEATURES.delete("#{three}/only.rb")
show "its target deleted", "alias", "only", "#{$dir}/link/only"
$LOAD_PATH.unshift(File.join($dir, "link"))
show "a linked entry", "only", "alias", "sub/a"

# --- A file that raises ---
file("one/raises.rb", "raise 'no' if ($times = ($times || 0) + 1) < 3")
show "raises", "raises", "raises", "raises", "raises"
# One that changes the list while it loads.
file("one/changes.rb", "$LOADED_FEATURES << 'while/loading.rb'\n$inner = [require('while/loading'), require('changes')]")
$VERBOSE = nil
show "changes the list", "changes", "changes", "while/loading"
puts $inner.inspect
file("one/empties.rb", "$LOADED_FEATURES.delete_if { |f| f.end_with?('/dots.rb') }")
show "deletes an entry", "dots", "empties", "dots", "dots", "empties"

# --- autoload ---
file("one/auto.rb", "module Auto; end")
file("one/later.rb", "module Later; end")
autoload :Auto, "auto"
autoload :Later, "later"
$ran.clear
puts [autoload?(:Auto), Auto, autoload?(:Auto), require("auto"), $ran.dup].inspect
puts [require("later"), autoload?(:Later), Later, $ran.dup].inspect
$LOADED_FEATURES << "#{one}/listed.rb"
file("one/listed.rb", "module Listed; end")
autoload :Listed, "listed"
puts [autoload?(:Listed), defined?(Listed)].inspect

# --- `load`, `resolve_feature_path` ask nothing of the list ---
$ran.clear
puts [load("a.rb"), load("a.rb"), $ran.dup, $LOAD_PATH.resolve_feature_path("a")[1].delete_prefix($dir)].inspect

# --- Changed on every `require` ---
answers = 20.times.map do |i|
  file("one/each#{i}.rb")
  $LOADED_FEATURES.insert(i, "each/entry#{i}.rb")
  [require("each#{i}"), require("each#{i}"), require("each/entry#{i}")]
end
puts answers.uniq.inspect
$LOADED_FEATURES.shift(20)
puts [ask("each/entry3")[0][0], ask("each3")].inspect

# --- In a Ractor ---
# Whatever a Ractor's `require` does, the file is loaded once, and the list
# is the main Ractor's as before.
file("one/shared.rb")
$VERBOSE = nil
Warning[:experimental] = false
Ractor.new { begin; require "shared"; rescue StandardError; end }.value
require "shared"
puts [require("shared"), $LOADED_FEATURES.count { |f| f.end_with?("/shared.rb") }].inspect

# --- `require_relative` ---
file("one/rel.rb", "$rel = [require_relative('rel_part'), require_relative('rel_part.rb'), require('rel_part')]")
file("one/rel_part.rb")
show "relative", "rel", "rel_part"
puts $rel.inspect

# --- Threads ---
file("one/slow.rb", "sleep 0.05\n$slow = ($slow || 0) + 1")
8.times { |i| file("one/t#{i}.rb", "sleep 0.01\n") }
$ran.clear
puts 4.times.map { Thread.new { require "slow" } }.map(&:value).tally.sort_by { |k, _| k ? 0 : 1 }.inspect
puts [$slow, $ran.tally].inspect
$ran.clear
puts 8.times.map { |i| Thread.new { [require("t#{i}"), require("t#{(i + 1) % 8}"), require("t#{i}")] } }.map(&:value).flatten.tally.sort_by { |k, _| k ? 0 : 1 }.inspect
puts $ran.tally.values.inspect
puts 8.times.map { |i| require "t#{i}" }.inspect
