# Record `cruby/GROUP.txt`, how each test of Active Support's own suite ends
# on CRuby 4.0.9 (#130):
#
#   ruby crates/rosicler-cli/tests/fixtures/activesupport/build.rb
#
# Runs `suite.rb` as `tests/activesupport.rs` runs it on Rosicler: a copy of
# `app/`, which `vendor.sh` vendors, with the gems of `../install/gems/` it
# needs unpacked beside it, in a `GEM_HOME`, and nothing listening where the
# suite looks for Redis and Memcached. Here the gems with a C extension are
# there too (`EXTENSIONS`), installed from rubygems.org, so what is recorded is
# the whole suite.
#
# Opt-in, never run by CI: it needs Ruby 4.0.9, the network, a C compiler and
# libxml2's headers. What it writes is committed.

require "fileutils"
require "tmpdir"

abort "build.rb: recorded on CRuby 4.0.9" unless RUBY_ENGINE == "ruby" && RUBY_VERSION == "4.0.9"

here = __dir__
# `tests/activesupport.rs` has the same list (`GEMS`).
gems = %w[minitest-6.1.0 minitest-mock-5.27.0 concurrent-ruby-1.3.8 connection_pool-2.5.5 i18n-1.14.8
  tzinfo-2.0.6 drb-2.3.2 base64-0.3.0 logger-1.7.0 builder-3.3.0 rexml-3.4.4 rack-3.2.6 rake-13.4.2 dalli-4.3.3 redis-6.0.0
  redis-client-0.30.1 listen-3.10.0 rb-inotify-0.11.1]
EXTENSIONS = %w[msgpack:1.8.0 nokogiri:1.19.7 libxml-ruby:6.0.0 ffi:1.17.4]

Dir.mktmpdir("as") do |dir|
  dir = File.realpath(dir)
  project = File.join(dir, "app")
  FileUtils.cp_r(File.join(here, "app"), project)
  home = File.join(dir, "gems")
  FileUtils.mkdir_p(File.join(home, "specifications"))
  load_path = gems.map do |gem|
    into = File.join(home, "gems", gem)
    FileUtils.mkdir_p(into)
    data = IO.popen(["tar", "-xOf", File.join(here, "../install/gems/#{gem}.gem"), "data.tar.gz"], "rb", &:read)
    IO.popen(["tar", "--no-same-owner", "-xzf", "-", "-C", into], "wb") { |tar| tar.write(data) }
    abort "build.rb: could not unpack #{gem}.gem" unless $?.success?
    name, _, version = gem.rpartition("-")
    lib = File.directory?(File.join(into, "lib", name, "concurrent")) ? "lib/#{name}" : "lib"
    File.write(File.join(home, "specifications", "#{gem}.gemspec"), <<~SPEC)
      Gem::Specification.new do |s|
        s.name = "#{name}"
        s.version = "#{version}"
        s.summary = "#{name}"
        s.authors = ["unpacked"]
        s.require_paths = ["#{lib}"]
      end
    SPEC
    "-I#{into}/#{lib}"
  end
  extensions = File.join(dir, "extensions")
  system("gem", "install", "--no-document", "--install-dir", extensions, *EXTENSIONS, exception: true)

  FileUtils.mkdir_p(File.join(here, "cruby"))
  %w[core_ext a-e f-m n-z].each do |group|
    results = File.join(dir, "#{group}.txt")
    env = {
      "PATH" => ENV["PATH"], "HOME" => dir, "TMPDIR" => dir, "LC_ALL" => "C.UTF-8", "TZ" => "UTC",
      "GEM_HOME" => home, "GEM_PATH" => [home, extensions, Gem.default_dir].join(":"),
      "PARALLEL_WORKERS" => "1", "REDIS_URL" => "redis://127.0.0.1:1/0", "MEMCACHE_SERVERS" => "127.0.0.1:1",
      "ACTIVESUPPORT_SUITE_RESULTS" => results
    }
    system(env, RbConfig.ruby, "-w", "-I#{here}/shims", *load_path, "-Ilib", "-I../railties/lib", "-Itest",
      File.join(here, "suite.rb"), group, chdir: File.join(project, "activesupport"), unsetenv_others: true,
      %i[out err] => File.join(dir, "#{group}.log"))
    abort "build.rb: #{group} did not pass:\n#{File.read(File.join(dir, "#{group}.log"))[-4000..]}" unless $?.success?
    File.write(File.join(here, "cruby", "#{group}.txt"), File.readlines(results).grep_v(/\A\t/).sort.join)
  end
end
