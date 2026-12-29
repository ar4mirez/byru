# Where this fixture's third-party files come from

`tests/activesupport.rs` runs Active Support's own test suite on Rosicler
(#130), so these are here, unchanged, from their upstream releases. `cruby/`,
how each test ends on CRuby 4.0.9, is what `build.rb` recorded; `differs/`
names the tests that end otherwise on Rosicler, each with its reason.

## Active Support: `app/`

`activesupport/lib/`, `activesupport/test/` and `activesupport/MIT-LICENSE` of
[Rails](https://github.com/rails/rails) at the `v8.1.4.1` tag, commit
`3f290b759c8e2ffe7c257951b1255740751355e4`, with the files of `tools/` and
`railties/lib/` the suite requires, verbatim: the source archive GitHub serves
for that tag, SHA-256
`a08256f76b83d174466ac9d7d75816922d5ad69fd03f3a2881cd7957a77fe457`, unpacked.
The packaged gem does not carry the suite. `vendor.sh` vendors them, and
`vendor.sh --check`, which CI's drift job runs, fails when any file differs
from upstream's. Rails is released under the MIT License,
`app/activesupport/MIT-LICENSE`.

## The gems the suite runs on: `../install/gems/`

The packaged gems rubygems.org serves, each checked by `vendor.sh` against the
SHA-256 its compact index lists:

| gem | license |
| --- | --- |
| `minitest-6.1.0.gem` | MIT |
| `minitest-mock-5.27.0.gem` | MIT |
| `concurrent-ruby-1.3.8.gem` | MIT |
| `connection_pool-2.5.5.gem` | MIT |
| `i18n-1.14.8.gem` | MIT |
| `tzinfo-2.0.6.gem` | MIT |
| `rake-13.4.2.gem` | MIT |
| `drb-2.3.2.gem` | Ruby, BSD-2-Clause |
| `base64-0.3.0.gem` | Ruby, BSD-2-Clause |
| `logger-1.7.0.gem` | Ruby, BSD-2-Clause |
| `builder-3.3.0.gem` | MIT |
| `rexml-3.4.4.gem` | BSD-2-Clause |
| `rack-3.2.6.gem` | MIT |
| `dalli-4.3.3.gem` | MIT |
| `redis-6.0.0.gem` | MIT |
| `redis-client-0.30.1.gem` | MIT |
| `listen-3.10.0.gem` | MIT |
| `rb-inotify-0.11.1.gem` | MIT |

They are test data: the test unpacks them beside the suite, and nothing of
them is built into Rosicler. `build.rb` also installs msgpack, nokogiri,
libxml-ruby and ffi, for the recording on CRuby alone.
