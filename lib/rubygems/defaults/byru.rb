# frozen_string_literal: true
#
# What Byru changes of RubyGems, which requires `rubygems/defaults/<engine>`
# for this as it loads.
#
# `byru install` gives a built-in gem an empty `lib/` in the GEM_HOME, so that
# every Ruby which reads that GEM_HOME loads its own (docs/package-manager.md,
# section 6). For json 3 Byru's own is not the standard library's: it is in
# `gems/` beside it, and goes on the load path where the gem's `lib/` would,
# whoever activates the gem, RubyGems or Bundler. A json 3 that has its files,
# as `gem install` leaves one, is itself.
module Gem
  module ByruJson # :nodoc:
    def full_require_paths
      paths = super
      return paths unless name == "json" && version.segments.first == 3
      return paths if paths.any? { |path| File.exist?(File.join(path, "json.rb")) }
      gems = File.join(File.dirname(RbConfig::CONFIG["rubylibdir"]), "gems")
      @full_require_paths = Dir.glob("json-3.*/lib", base: gems).map { |path| File.join(gems, path) }
    end
  end
  BasicSpecification.prepend(ByruJson)
end
