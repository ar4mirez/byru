# Where this fixture's third-party files come from

`tests/concurrent_ruby.rs` runs concurrent-ruby's own specs of the parts
`gems/concurrent-ruby-rosicler` patches, on Rosicler (#130) with RSpec, so both
are here, unchanged, from upstream.

## concurrent-ruby's specs: `app/spec/`

Files of the `spec/` directory of
[concurrent-ruby](https://github.com/ruby-concurrency/concurrent-ruby) at the
`v1.3.8` tag, verbatim: the source archive GitHub serves for that tag, SHA-256
`ebe39e7dc15793d24161a04283f2f3ed634a4b4c1fa57ea916adf4dc57de40e3`. The
packaged gem does not carry its suite. One is not the release's:
`concurrent/collection/map/synchronized_map_backend_spec.rb` is by femto, from
the pull request the gem's first patch comes from,
https://github.com/ruby-concurrency/concurrent-ruby/pull/1147, at commit
`4ad587f9c549df18fa4079eacc68cd96481c9c5b`.
`gems/concurrent-ruby-rosicler/vendor.sh` vendors them, and `vendor.sh
--check`, which CI's drift job runs, fails when any differs from upstream's.

concurrent-ruby is released under the MIT License; its text, with the copyright
holders, is `gems/concurrent-ruby-rosicler/LICENSE-concurrent-ruby`, upstream's
`LICENSE.txt`.

## The gems: `../install/gems/`

The packaged gems rubygems.org serves, each checked against the SHA-256 its
compact index lists (`index/info/`), which `build.rb` fetched:
`concurrent-ruby-1.3.8.gem` (MIT), and RSpec's, which `../nio4r/NOTICE.md`
lists with their licenses.
