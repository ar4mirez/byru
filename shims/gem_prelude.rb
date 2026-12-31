# Byru's gem prelude (docs/cli.md, "What every program starts with").
#
# CRuby's `gem_prelude.rb`, which every `ruby` runs before the `-r` files and
# the program. The CLI defines `Gem`, `ErrorHighlight` and `DidYouMean` as
# empty modules first for the features the command line leaves on, as `ruby.c`
# does, and this loads what each one stands for: `--disable-gems` leaves them
# all undefined, `--disable=error_highlight` and `--disable=did_you_mean` one.
#
# ponytail: CRuby's prelude also loads `syntax_suggest/core_ext`; Byru does not
# yet, so `--enable` naming it changes nothing. It wants a slice of its own.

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
  require "error_highlight"
rescue LoadError
  warn "`error_highlight' was not loaded."
end if defined?(ErrorHighlight)

begin
  require "did_you_mean"
rescue LoadError
  warn "`did_you_mean' was not loaded."
end if defined?(DidYouMean)
