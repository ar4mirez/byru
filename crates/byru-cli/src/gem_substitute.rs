//! Rosicler-native gems: what they are called, which version of one stands in
//! for which upstream version, and which of a substitute's builds Rosicler
//! installs (docs/package-manager.md, section 6).
//!
//! A Rosicler-native gem is published to rubygems.org under its own name,
//! `<gem>-rosicler`, with ordinary RubyGems platforms. Stock Bundler resolves
//! dependencies by name, so it never picks `pg-rosicler` in place of `pg`. Rosicler
//! resolves the Gemfile exactly as Bundler would, and then at install time puts
//! the substitute in place of the locked gem. The lockfile never mentions
//! Rosicler. An earlier scheme, the platform `<cpu>-<os>-rosicler`, was dropped
//! because RubyGems reads most of those spellings as plain platforms
//! (`arm64-darwin-rosicler` is `arm64-darwin`). The gem_platform tests keep the
//! record of that.
//!
//! - **Name**: [`substitute_name`]. The name only says what a substitute is
//!   called. Whether a gem is substituted is decided by Rosicler's own list, not
//!   by a name that ends in `-rosicler`, because anyone can push such a name.
//!   It happened with the suffix used before, `-spinel`: rubygems.org has a
//!   `bundler-spinel` that was never this project's.
//! - **Version**: a substitute's version is the upstream version string, then
//!   `.` and a revision, a positive decimal integer with no leading zero:
//!   `pg 1.5.0` is substituted by `pg-rosicler 1.5.0.1`, `1.5.0.2`, and so on
//!   ([`substitute_version`], [`revision_of`]). The match is on the locked
//!   string, so `1.5` and `1.5.0` are different upstreams even though RubyGems
//!   calls them equal. No `Gem::Requirement` says this (`~> 1.5.0.1` also
//!   admits `1.5.0.1.2`, a revision of an upstream `1.5.0.1`), so the rule is
//!   a function rather than a requirement.
//! - **Build**: [`pick`] chooses, among the builds that `Gem.platforms` (`ruby`
//!   and the local platform) accepts, the highest revision, and within it the
//!   platform RubyGems ranks best (`sort_best_platform_match`).
//!
//! - **List**: [`List`]. Rosicler's own list of substituted gems,
//!   [`SUBSTITUTED`], and the names [`ENV`] adds to it.
//! - **Dependencies**: [`unlocked_dependencies`]. A substitute may need only
//!   gems upstream needs, at versions the lockfile locks, since the lockfile
//!   holds nothing else.
//!
//! The installer (`install.rs`, #112) reads a listed gem's substitute's
//! `/info` from the source the locked gem comes from, picks a build, fetches
//! it into the store, links it into the GEM_HOME under the locked identity,
//! and records it in `.rosicler/substitutions.json`. The lockfile is never
//! touched: it is resolved before any of this, as Bundler resolves it.

use std::num::NonZeroU64;

use crate::gem_platform::{GemPlatform, Platform, match_platforms, sort_best_platform_match};
use crate::gem_requirement::Requirement;
use crate::gem_version::Version;

/// What a Rosicler-native gem's name adds to the upstream name.
pub const SUFFIX: &str = "-rosicler";

/// The gems Rosicler substitutes: a name joins once the project owns its
/// `<gem>-rosicler` on rubygems.org, so that nobody else's gem of that name is
/// ever installed in a gem's place.
///
/// ponytail: empty, as the project owns no such name yet (`pg-rosicler` and
/// `sqlite3-rosicler` are the first planned, docs/roadmap.md). Upgrade: add
/// each name here as its substitute is published.
pub const SUBSTITUTED: &[&str] = &[];

/// Where the Rosicler-native gems list is explained, with how to try a
/// substitute before it is listed: what `rosicler install` points at when a
/// locked gem has a C extension and nothing stands in for it (#898).
pub const LIST_URL: &str =
    "https://github.com/ar4mirez/rosicler/blob/main/docs/package-manager.md#6-native-extensions";

/// The environment variable whose comma-separated names join
/// [`SUBSTITUTED`] for one run: a substitute's author trying it from their
/// own source before it is listed, and the integration tests. Setting it
/// trusts whatever `<gem>-rosicler` the locked gem's source serves.
pub const ENV: &str = "ROSICLER_SUBSTITUTES";

/// The gems one install substitutes: [`SUBSTITUTED`] and what [`ENV`] adds.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct List {
    names: Vec<String>,
}

impl List {
    /// [`SUBSTITUTED`] and the names in `extra`, a comma-separated list as
    /// [`ENV`] holds it; empty names and whitespace around one are dropped.
    pub fn new(extra: Option<&str>) -> List {
        let mut names: Vec<String> = SUBSTITUTED.iter().map(|&n| n.to_owned()).collect();
        for name in extra.unwrap_or("").split(',').map(str::trim) {
            if !name.is_empty() && !names.iter().any(|n| n == name) {
                names.push(name.to_owned());
            }
        }
        List { names }
    }

    /// The list for this process: [`SUBSTITUTED`] and [`ENV`]'s names.
    pub fn from_env() -> List {
        List::new(std::env::var(ENV).ok().as_deref())
    }

    /// Whether `gem` is substituted.
    pub fn contains(&self, gem: &str) -> bool {
        self.names.iter().any(|n| n == gem)
    }

    /// The listed gem `name` is the substitute of, if any: `pg` for
    /// `pg-rosicler` when `pg` is listed, and none while it is not.
    pub fn upstream_of<'a>(&self, name: &'a str) -> Option<&'a str> {
        name.strip_suffix(SUFFIX)
            .filter(|upstream| self.contains(upstream))
    }
}

/// A runtime dependency of a substitute that the lockfile does not provide.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unlocked<'a, 'v> {
    pub name: &'a str,
    pub requirement: &'a Requirement,
    /// The version the lockfile locks for `name`; `None` when the locked
    /// upstream gem does not depend on `name`, so the lockfile was not
    /// resolved for it.
    pub locked: Option<&'v Version>,
}

/// The runtime dependencies of a substitute that the lockfile does not
/// provide, in the substitute's order: those the locked upstream gem does
/// not depend on, and those whose requirement the version the lockfile
/// locks (`locked`, over all its specs) does not satisfy. `bundler` is never
/// one: as in `SpecSet#valid?`, it is the Bundler the lockfile is written
/// for, never a locked spec. A substitute with any cannot be installed in
/// upstream's place.
pub fn unlocked_dependencies<'a, 'v>(
    substitute: &'a [(String, Requirement)],
    upstream: &[(String, Requirement)],
    locked: impl Fn(&str) -> Option<&'v Version>,
) -> Vec<Unlocked<'a, 'v>> {
    substitute
        .iter()
        .filter(|(name, _)| name != "bundler")
        .filter_map(|(name, requirement)| {
            let locked = upstream
                .iter()
                .any(|(u, _)| u == name)
                .then(|| locked(name))
                .flatten();
            match locked {
                Some(version) if requirement.satisfied_by(version) => None,
                locked => Some(Unlocked {
                    name,
                    requirement,
                    locked,
                }),
            }
        })
        .collect()
}

/// The name of `gem`'s Rosicler-native substitute: `pg` is `pg-rosicler`. `gem`
/// comes from Rosicler's own list of substituted gems, all valid RubyGems names.
pub fn substitute_name(gem: &str) -> String {
    format!("{gem}{SUFFIX}")
}

/// Revision `revision` of the substitute for `upstream`: `1.5.0` and 2 give
/// `1.5.0.2`. `upstream` is spelled as RubyGems normalizes it, so `2.0.0-rc1`
/// gives `2.0.0.pre.rc1.1`, and a substitute for a prerelease is itself a
/// prerelease.
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "the rule's other direction, for publishing a substitute; install reads revisions with `revision_of`"
    )
)]
pub fn substitute_version(upstream: &Version, revision: NonZeroU64) -> Version {
    let joined = format!("{}.{revision}", upstream.as_str());
    // A version followed by `.` and digits is still a version: the pattern
    // allows any number of `.`-separated segments after the first.
    Version::new(&joined).expect("a version with a numeric segment appended is a version")
}

/// The revision `candidate` is of the substitute for `upstream`, or `None`
/// when it is not one: its string must be `upstream`'s, a `.`, then a
/// positive decimal integer with no leading zero. A revision too large for
/// 64 bits counts as none.
pub fn revision_of(upstream: &Version, candidate: &Version) -> Option<NonZeroU64> {
    let digits = candidate
        .as_str()
        .strip_prefix(upstream.as_str())?
        .strip_prefix('.')?;
    // No leading zero: `1.5.0.01` and `1.5.0.0` would compare equal to
    // `1.5.0.1` and `1.5.0` under `Gem::Version#<=>`.
    if digits.starts_with('0') || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    digits.parse().ok()
}

/// One published build of a substitute, as a compact-index `/info` line names
/// it: a version and a platform.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Build {
    pub version: Version,
    pub platform: GemPlatform,
}

/// The build of a substitute that Rosicler installs in place of `upstream` on
/// `local`, or `None` when no build fits. Among the revisions of `upstream`
/// ([`revision_of`]) whose platform `Gem.platforms` accepts (`ruby` and the
/// local platform, [`match_platforms`]), the highest revision wins, and among
/// its builds the one `sort_best_platform_match` ranks first. A build for
/// another upstream version is never chosen, however close it is.
pub fn pick<'a>(upstream: &Version, builds: &'a [Build], local: &Platform) -> Option<&'a Build> {
    let local = GemPlatform::Platform(local.clone());
    let platforms = [GemPlatform::Ruby, local.clone()];
    let fitting: Vec<(NonZeroU64, &Build)> = builds
        .iter()
        .filter(|build| match_platforms(&build.platform, &platforms))
        .filter_map(|build| Some((revision_of(upstream, &build.version)?, build)))
        .collect();
    let newest = fitting.iter().map(|&(revision, _)| revision).max()?;
    let mut best: Vec<&Build> = fitting
        .into_iter()
        .filter(|&(revision, _)| revision == newest)
        .map(|(_, build)| build)
        .collect();
    sort_best_platform_match(&mut best, &local, |build| &build.platform);
    best.first().copied()
}

/// The upstream versions `builds` has a substitute for on `local`, lowest
/// first: those for which [`pick`] finds a build.
pub fn upstream_versions(builds: &[Build], local: &Platform) -> Vec<Version> {
    let platforms = [GemPlatform::Ruby, GemPlatform::Platform(local.clone())];
    let mut versions: Vec<Version> = builds
        .iter()
        .filter(|build| match_platforms(&build.platform, &platforms))
        .filter_map(|build| {
            let (upstream, _) = build.version.as_str().rsplit_once('.')?;
            let upstream = Version::new(upstream).ok()?;
            revision_of(&upstream, &build.version)?;
            Some(upstream)
        })
        .collect();
    versions.sort_by(|a, b| a.cmp(b).then_with(|| a.as_str().cmp(b.as_str())));
    versions.dedup_by(|a, b| a.as_str() == b.as_str());
    versions
}

#[cfg(test)]
mod tests;
