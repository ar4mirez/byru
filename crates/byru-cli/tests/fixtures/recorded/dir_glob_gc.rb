# `Dir.glob` and `File.fnmatch` with a collection at every allocation, from
# threads and from a `Ractor`.
require "tmpdir"

def stressed
  GC.stress = true
  yield
ensure
  GC.stress = false
end

Dir.mktmpdir do |top|
  Dir.chdir(top) do
    %w[a a/b a/b/c .h].each { |d| Dir.mkdir(d) }
    %w[a/x.rb a/b/x.rb a/b/c/y.rb x.rb .h/x.rb].each { |f| File.write(f, "") }
    p stressed { Dir.glob("a/x.rb") }, stressed { Dir.glob("*") }, stressed { Dir.glob("**/*.rb") }
    p stressed { Dir.glob("{a,.h}/{x,b}*") }, stressed { Dir.glob("**/{x.rb,c}", File::FNM_DOTMATCH) }, stressed { Dir.glob(["a\\/b", "a//b/"], base: ".") }
    p stressed { File.fnmatch("{a,b{c,d}}*[x-z]", "bd-\u00e9y", File::FNM_EXTGLOB) }, stressed { File.fnmatch("**/\u3042?", "a/b/\u3042c", File::FNM_PATHNAME) }
    p((stressed { File.fnmatch("[a-z]", "\xff") } rescue [$!.class, $!.message]))

    p Array.new(4) { |i| Thread.new { Array.new(20) { Dir.glob(i.even? ? "**/*.rb" : "{a,b}/*") }.uniq } }.map(&:value)
    ractor = Ractor.new(top) { |dir| [Dir.glob("**/*.rb", base: dir), Dir.glob("{a,x}*", base: dir), File.fnmatch("{a,b}*", "bc", File::FNM_EXTGLOB)] }
    p ractor.value
  end
end
