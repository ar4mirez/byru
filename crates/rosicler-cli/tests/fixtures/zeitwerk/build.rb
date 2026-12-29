# Record `suite.txt`, how each test of Zeitwerk's own suite ends on CRuby
# 4.0.9 (#130):
#
#   ruby crates/rosicler-cli/tests/fixtures/zeitwerk/build.rb
#
# Runs `suite.rb` as `tests/zeitwerk.rs` runs it on Rosicler: a copy of `app/`,
# which `vendor.sh` vendors, with the gems of `../install/gems/` it needs
# unpacked beside it and put on the load path, in a directory with no hidden
# one in its path, since Zeitwerk ignores what is under one and its tests
# manage files under `test/tmp/`. Offline, and nothing is installed.
#
# Opt-in, never run by CI: it needs Ruby 4.0.9. `suite.txt` is committed.

require "fileutils"
require "tmpdir"

abort "build.rb: suite.txt is recorded on CRuby 4.0.9" unless RUBY_ENGINE == "ruby" && RUBY_VERSION == "4.0.9"

here = __dir__
# `tests/zeitwerk.rs` has the same list (`GEMS`).
gems = %w[minitest-6.1.0 minitest-focus-1.4.1 minitest-mock-5.27.0 minitest-proveit-1.0.1
  minitest-reporters-1.8.0 ansi-1.6.1 warning-1.6.0]

Dir.mktmpdir do |dir|
  dir = File.realpath(dir)
  abort "build.rb: #{dir} is under a hidden directory; set TMPDIR" if dir.include?("/.")
  project = File.join(dir, "project")
  FileUtils.cp_r(File.join(here, "app"), project)
  load_path = gems.map do |gem|
    into = File.join(dir, "gems", gem)
    FileUtils.mkdir_p(into)
    data = IO.popen(["tar", "-xOf", File.join(here, "../install/gems/#{gem}.gem"), "data.tar.gz"], "rb", &:read)
    IO.popen(["tar", "--no-same-owner", "-xzf", "-", "-C", into, "lib"], "wb") { |tar| tar.write(data) }
    abort "build.rb: could not unpack #{gem}.gem" unless $?.success?
    "-I#{into}/lib"
  end
  results = File.join(dir, "results.txt")
  env = { "ZEITWERK_SUITE_RESULTS" => results, "RUBYOPT" => nil, "RUBYLIB" => nil, "LC_ALL" => "C.UTF-8" }
  system(env, RbConfig.ruby, *load_path, "-Ilib", "-Itest", File.join(here, "suite.rb"), chdir: project)
  File.write(File.join(here, "suite.txt"), File.readlines(results).grep_v(/\A\t/).sort.join)
end
