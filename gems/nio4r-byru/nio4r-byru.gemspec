# The nio4r gem for Byru (#115, docs/package-manager.md, section 6, step
# 2): upstream nio4r 2.8.1's Ruby API, its `lib/` unchanged, its C half in
# Ruby (`lib/nio4r_ext.rb`) over a `.byru` extension built with
# `byru-ext` (`ext/nio4r_byru`) that makes the epoll or kqueue calls
# upstream has libev make.
#
# `byru install` installs it in place of a locked `nio4r 2.8.1`; its
# version is that version and a revision. Like a precompiled gem it ships its
# extension built and lists no `extensions`, so `build.rb`, which builds the
# extension and the `.gem` for this machine's platform, sets `platform` and
# adds the library to `files`.
Gem::Specification.new do |s|
  s.name = "nio4r-byru"
  s.version = "2.8.1.1"
  s.summary = "The nio4r gem's Ruby API for Byru, on a byru-ext extension"
  s.description = "Byru's substitute for nio4r 2.8.1: `byru install` installs it in place " \
                  "of a locked nio4r 2.8.1, and `require \"nio\"` loads it. It runs only on Byru."
  s.authors = ["Byru"]
  s.licenses = ["MIT"]
  s.homepage = "https://github.com/ar4mirez/byru"
  s.metadata = {"source_code_uri" => "https://github.com/ar4mirez/byru/tree/main/gems/nio4r-byru"}
  s.files = Dir.chdir(__dir__) { Dir["lib/**/*.rb"].sort } + ["LICENSE-nio4r"]
  s.require_paths = ["lib"]
  # Upstream's floor; Byru is Ruby 4.0.
  s.required_ruby_version = ">= 2.6"
end
