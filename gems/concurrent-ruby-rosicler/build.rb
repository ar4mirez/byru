# Build the concurrent-ruby-rosicler gem:
#
#   rosicler run gems/concurrent-ruby-rosicler/build.rb [--out DIR]
#   ruby gems/concurrent-ruby-rosicler/build.rb [--out DIR]
#
# writes `concurrent-ruby-rosicler-1.3.8.1.gem` into DIR (default: the current
# directory), packaged by RubyGems' own `Gem::Package.build` from
# `concurrent-ruby-rosicler.gemspec`. It is pure Ruby: nothing is compiled, and
# the one gem is for every platform.
#
# Nothing is published. Publishing to rubygems.org waits until the project
# owns the name (docs/roadmap.md).

require "fileutils"
require "optparse"
require "rubygems/package"
require "tmpdir"

here = __dir__
out = Dir.pwd
OptionParser.new { |o| o.on("--out DIR") { |v| out = File.expand_path(v) } }.parse!

gem = Dir.mktmpdir("concurrent-ruby-rosicler") do |stage|
  spec = Gem::Specification.load(File.join(here, "concurrent-ruby-rosicler.gemspec"))
  spec.files.each do |file|
    FileUtils.mkdir_p(File.dirname(File.join(stage, file)))
    FileUtils.cp(File.join(here, file), File.join(stage, file))
  end
  Dir.chdir(stage) do
    file = Gem::Package.build(spec)
    FileUtils.mkdir_p(out)
    FileUtils.mv(file, File.join(out, file))
    File.join(out, file)
  end
end
puts gem
