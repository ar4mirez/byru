# The concurrent-ruby gem for Rosicler (#130, docs/package-manager.md, section
# 6, step 2): upstream concurrent-ruby 1.3.8's `lib/` with the two patches in
# `patches/`, which say what they change and why. Pure Ruby, so one gem, of
# platform `ruby`, serves every platform Rosicler runs on.
#
# `rosicler install` installs it in place of a locked `concurrent-ruby 1.3.8`;
# its version is that version and a revision.
Gem::Specification.new do |s|
  s.name = "concurrent-ruby-rosicler"
  s.version = "1.3.8.1"
  s.summary = "The concurrent-ruby gem, patched for Rosicler"
  s.description = "Rosicler's substitute for concurrent-ruby 1.3.8: `rosicler install` installs it in " \
                  "place of a locked concurrent-ruby 1.3.8, and `require \"concurrent\"` loads it."
  s.authors = ["Rosicler"]
  s.licenses = ["MIT"]
  s.homepage = "https://github.com/ar4mirez/rosicler"
  s.metadata = {"source_code_uri" => "https://github.com/ar4mirez/rosicler/tree/main/gems/concurrent-ruby-rosicler"}
  s.files = Dir.chdir(__dir__) { Dir["lib/**/*.rb"].sort + Dir["patches/*.patch"].sort } + ["LICENSE-concurrent-ruby"]
  # Upstream's: `lib/concurrent-ruby`, not `lib`.
  s.require_paths = ["lib/concurrent-ruby"]
  # Upstream's floor; Rosicler is Ruby 4.0.
  s.required_ruby_version = ">= 2.3"
end
