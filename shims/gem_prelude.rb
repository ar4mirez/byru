# Byru's gem prelude (docs/cli.md, "What every program starts with").
#
# CRuby's `gem_prelude.rb`, which every `ruby` runs before the `-r` files and
# the program. The CLI defines `Gem` and `DidYouMean` as empty modules first
# for the features the command line leaves on, as `ruby.c` does, and this
# loads what each one stands for: `--disable-gems` leaves both undefined,
# `--disable=did_you_mean` the second.
#
# ponytail: CRuby's prelude also loads `error_highlight` and
# `syntax_suggest/core_ext`; Byru does not yet, so `--enable` naming them
# changes nothing. Each wants its own slice: error_highlight reads the code
# at a backtrace location, which needs `RubyVM::AbstractSyntaxTree`.

begin
  require "rubygems"
rescue LoadError => e
  raise unless e.path == "rubygems"

  warn "`RubyGems' were not loaded."
else
  require "bundled_gems"

  # In an app whose lock names json 3, `require "json"` is that json from the
  # first line, before `Bundler.setup` too: json is a default gem, and
  # `Kernel#require` activates the newest one installed. The other built-in
  # gems have one version, which the load path ends with, and no need to be
  # registered. The gemspec `byru install` writes for a built-in says that it
  # is one; it is in a compiled app too, where the directory has no
  # `.byru-gem`. A json 3 that a `gem install` left in a GEM_HOME is not Byru's.
  if (home = ENV["GEM_HOME"]) &&
      (path = Dir.glob("specifications/json-3{,.*}.gemspec", base: home).max) &&
      File.read(File.join(home, path)).include?("Byru's built-in json 3")
    spec = Gem::Specification.load(File.join(home, path))
    # Its files are Byru's own: see `lib/rubygems/defaults/byru.rb`.
    spec.files = Dir.glob("lib/**/*.rb", base: File.dirname(spec.full_require_paths.first))
    Gem.register_default_spec(spec)
  end
end if defined?(Gem)

begin
  require "did_you_mean"
rescue LoadError
  warn "`did_you_mean' was not loaded."
end if defined?(DidYouMean)
