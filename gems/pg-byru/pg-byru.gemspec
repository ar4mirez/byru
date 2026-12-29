# The pg gem for Byru (#114, docs/package-manager.md, section 6, step 2):
# upstream pg 1.7.0's Ruby API, its `lib/` unchanged, its C half in Ruby
# (`lib/pg_ext.rb` and `lib/pg_ext/`) over a `.byru` extension built with
# `byru-ext` (`ext/pg_byru`), linked with the system's libpq.
#
# `byru install` installs it in place of a locked `pg 1.7.0`; its version
# is that version and a revision. Like a precompiled gem it ships its
# extension built and lists no `extensions`, so `build.rb`, which builds the
# extension and the `.gem` for this machine's platform, sets `platform` and
# adds the library to `files`.
Gem::Specification.new do |s|
  s.name = "pg-byru"
  s.version = "1.7.0.1"
  s.summary = "The pg gem's Ruby API for Byru, on a byru-ext extension over libpq"
  s.description = "Byru's substitute for pg 1.7.0: `byru install` installs it in place " \
                  "of a locked pg 1.7.0, and `require \"pg\"` loads it. It runs only on Byru, " \
                  "and needs the system's libpq."
  s.authors = ["Byru"]
  s.licenses = ["MIT", "BSD-2-Clause"]
  s.homepage = "https://github.com/ar4mirez/byru"
  s.metadata = {"source_code_uri" => "https://github.com/ar4mirez/byru/tree/main/gems/pg-byru"}
  s.files = Dir.chdir(__dir__) { Dir["lib/**/*.rb"].sort } + ["LICENSE-pg", "BSDL-pg"]
  s.require_paths = ["lib"]
  # Upstream's floor; Byru is Ruby 4.0.
  s.required_ruby_version = ">= 3.1"
end
