# Where this fixture's third-party files come from

`tests/unicode.rs` checks `String#unicode_normalize` and
`String#each_grapheme_cluster` against Unicode's own conformance data (#130).
The files under `ucd/` are Unicode 17.0.0's, verbatim, from the
[Unicode Character Database](https://www.unicode.org/Public/17.0.0/ucd/):

| file | from | SHA-256 |
| --- | --- | --- |
| `NormalizationTest.txt` | `NormalizationTest.txt` | `5019ffd530751a741900c849c0e010332f142a3612234639bd200b82138a87db` |
| `GraphemeBreakTest.txt` | `auxiliary/GraphemeBreakTest.txt` | `e2d134d2c52919bace503ebb6a551c1855fe1a1faec18478c78fff254a1793ec` |

They are under the Unicode License v3, `ucd/LICENSE.txt`, which is
<https://www.unicode.org/license.txt>. `vendor.sh` vendors them, and
`vendor.sh --check`, which CI's drift job runs, fails when either differs from
upstream's. They are test data: nothing of them is built into Rosicler.
