# Where this fixture's third-party files come from

`tests/zeitwerk.rs` runs Zeitwerk's own test suite on Rosicler (#130), so these
are here, unchanged, from their upstream releases.

## Zeitwerk: `app/`

`lib/`, `test/` and `MIT-LICENSE` of [Zeitwerk](https://github.com/fxn/zeitwerk)
at the `v2.8.3` tag, commit `607973fc0bd8c3131d1651d2558ebcd006dbf69b`,
verbatim: the source archive GitHub serves for that tag, SHA-256
`a902312092acaa336907801f8efd91df35455b2481d7a0a75d758dcbd5f31db4`, unpacked.
Zeitwerk's packaged gem does not carry its suite. `vendor.sh` vendors them, and
`vendor.sh --check`, which CI's drift job runs, fails when any file differs
from upstream's. Zeitwerk is released under the MIT License, `app/MIT-LICENSE`.

## The gems the suite runs on: `../install/gems/`

The packaged gems rubygems.org serves, each checked by `vendor.sh` against the
SHA-256 its compact index lists:

| gem | license |
| --- | --- |
| `minitest-6.1.0.gem` | MIT |
| `minitest-focus-1.4.1.gem` | MIT |
| `minitest-mock-5.27.0.gem` | MIT |
| `minitest-proveit-1.0.1.gem` | MIT |
| `minitest-reporters-1.8.0.gem` | MIT |
| `ansi-1.6.1.gem` | BSD-2-Clause |
| `warning-1.6.0.gem` | MIT |

They are test data: the test unpacks them beside the suite, and nothing of
them is built into Rosicler. minitest 6 also depends on `prism` and `drb`, which
only its command line and its parallel server load; the suite loads neither.
