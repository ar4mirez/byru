//! Built-in gems at install time (#83, docs/package-manager.md, section 6,
//! step 1).
//!
//! Byru ships some default gems inside the binary: their Ruby halves are
//! upstream's files, vendored in `stdlib/` or embedded from `lib/`, and their
//! C halves are Byru primitives (engine.md, "Built-in gems"). When a
//! lockfile pins one of them, `byru install` uses the built-in copy rather
//! than the gem: the gem is neither fetched nor unpacked, so its `ext/` is
//! never built and nothing compiled is written. The lockfile is left as
//! Bundler wrote it, still naming the gem's own version; only what is
//! installed changes.
//!
//! The GEM_HOME gets the locked identity, as a Byru-native substitute's
//! would: `specifications/<full name>.gemspec` with the locked name, version
//! and platform and the lockfile's runtime dependencies, no extensions and no
//! executables, and `gems/<full name>` a copy of a directory of Byru's
//! own whose `lib/` is empty. `Bundler.setup` therefore finds the gem the lock
//! names and activates it, and `require` finds the built-in where it always
//! does: an embedded `lib/<name>.rb` before the load path, the standard
//! library's on the load path.
//!
//! The version Byru ships and the version the lock pins may differ ([`skew`]):
//! a different patch version is silent, a different minor version warns, and
//! a different major version fails the install before anything is written,
//! because the gem's Ruby half may expect a different primitive surface.
//!
//! `json` is shipped at two major versions, and the lock's pin picks the one
//! an app gets ([`closest`]). The standard library's is json 2, which every
//! program without a pin has. The Ruby half of json 3 is the packaged gem's,
//! in the standard library's `gems/` and off the load path ([`Builtin::packaged`]).
//! The GEM_HOME's `lib/` is empty for it too, since CRuby reads the same
//! GEM_HOME and has a json of its own: activating the gem on Byru is what
//! puts Byru's ahead of the standard library's (`lib/rubygems/defaults/byru.rb`).

use std::path::{Path, PathBuf};

use crate::gem_version::{Segment, Version};
use crate::resolver::Spec;

/// A gem Byru ships as a built-in, and the version it ships.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Builtin {
    pub name: &'static str,
    pub version: &'static str,
    /// Whether its Ruby half is in `stdlib/gems/` rather than where every
    /// program's `require` finds it.
    pub packaged: bool,
}

impl Builtin {
    /// Its version, to compare with a locked one.
    pub fn version(&self) -> Version {
        Version::new(self.version).expect("a built-in's version is a version")
    }

    /// The `lib/` of a [`Builtin::packaged`] one.
    pub fn packaged_lib(&self) -> Option<PathBuf> {
        let full_name = format!("{}-{}", self.name, self.version);
        self.packaged
            .then(|| crate::stdlib::gem_directory(&full_name))
            .flatten()
            .map(|dir| dir.join("lib"))
    }
}

/// A built-in every program can require.
const fn standard(name: &'static str, version: &'static str) -> Builtin {
    Builtin {
        name,
        version,
        packaged: false,
    }
}

/// The built-in gems a lockfile's pin is substituted for, each at the version
/// its Ruby source claims (an integration test, `tests/builtin_gem.rs`,
/// requires each one and checks its runtime constant).
///
/// ponytail: only the built-ins whose source names a gem version are listed.
/// `monitor` (#46) declares none, `socket` and `objspace` are not gems, and
/// `racc` is not a built-in yet, so a lock pinning it installs the gem
/// itself, as before. Upgrade: add each one here with its version when it
/// lands.
///
/// `openssl` is listed from its first phase (#106: digests, HMAC, random
/// bytes), because the gem itself cannot be installed in its place: its
/// `lib/openssl.rb` requires `openssl.so`, a CRuby C extension Byru never
/// builds. A program that needs a part not there yet (`PKCS7`, `PKCS12`,
/// `OCSP`) finds the constant undefined, as it would with no openssl.
///
/// `prism` is the gem with the C library of the same package, linked for it
/// alone (`lib/prism/prism.rb`): its Ruby half reads the serialized trees of
/// its own release only. It is not the Prism that parses programs. The gem at
/// another version could not load here: its C half is a CRuby extension, and
/// the backend it has for other engines needs the `ffi` gem, which is one too.
pub const BUILTINS: &[Builtin] = &[
    standard("bigdecimal", "4.0.1"),
    standard("date", "3.5.1"),
    standard("digest", "3.2.1"),
    standard("etc", "1.4.6"),
    standard("fcntl", "1.3.0"),
    standard("fiddle", "1.1.8"),
    standard("io-console", "0.8.2"),
    standard("json", "2.18.0"),
    Builtin {
        name: "json",
        version: "3.3.2",
        packaged: true,
    },
    standard("openssl", "4.0.2"),
    standard("prism", "2.3.0"),
    standard("psych", "5.3.1"),
    standard("stringio", "3.2.0"),
    standard("strscan", "3.1.6"),
    standard("zlib", "3.2.3"),
];

/// Every version Byru ships of the gem named `name`, oldest first.
pub fn versions(name: &str) -> impl Iterator<Item = Builtin> {
    BUILTINS.iter().copied().filter(move |b| b.name == name)
}

/// The built-in that stands in for `locked` of the gem named `name`, if Byru
/// ships that gem: the one of its major version, or the nearest when there is
/// none, which [`skew`] then refuses: the next one up, or the newest.
pub fn closest(name: &str, locked: &Version) -> Option<Builtin> {
    versions(name)
        .find(|b| skew(locked, &b.version()) != Skew::Major)
        .or_else(|| versions(name).find(|b| b.version() > *locked))
        .or_else(|| versions(name).last())
}

/// How far a locked version is from the built-in's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Skew {
    /// The same major and minor version: the built-in is used, silently.
    Patch,
    /// The same major version, another minor: the built-in is used, with a
    /// warning.
    Minor,
    /// Another major version: the install fails.
    Major,
}

/// The `i`th release segment of `version`, `0` past its end, as RubyGems
/// pads a shorter version when it compares two.
fn segment(version: &Version, i: usize) -> Segment {
    version
        .canonical_segments()
        .get(i)
        .cloned()
        .unwrap_or_else(|| Segment::Number("0".to_owned()))
}

/// The skew between `locked` and the built-in's `shipped` version: their
/// first segments are the major version, their second the minor.
pub fn skew(locked: &Version, shipped: &Version) -> Skew {
    if segment(locked, 0) != segment(shipped, 0) {
        Skew::Major
    } else if segment(locked, 1) != segment(shipped, 1) {
        Skew::Minor
    } else {
        Skew::Patch
    }
}

/// The directory `gems/<full name>` is a copy of for a built-in: Byru's own,
/// under its home, with an empty `lib/`, so the gem's require path is there
/// and adds nothing to what `require` finds.
fn gem_dir(home: &Path, builtin: Builtin) -> PathBuf {
    home.join("builtin")
        .join(format!("{}-{}", builtin.name, builtin.version))
}

/// The directory `gems/<full name>` is a copy of for a built-in, made if it
/// is not there.
pub fn make_gem_dir(home: &Path, builtin: Builtin) -> std::io::Result<PathBuf> {
    let dir = gem_dir(home, builtin);
    std::fs::create_dir_all(dir.join("lib"))?;
    Ok(dir)
}

/// A YAML string, single-quoted, as Psych quotes one that would otherwise
/// read as something else.
fn quoted(s: &str) -> String {
    format!("'{}'", s.replace('\'', "''"))
}

fn requirement_yaml(out: &mut String, indent: &str, list: &[(String, String)]) {
    out.push_str(&format!(
        "{indent}!ruby/object:Gem::Requirement\n{indent}  requirements:\n"
    ));
    for (op, version) in list {
        out.push_str(&format!(
            "{indent}  - - {}\n{indent}    - !ruby/object:Gem::Version\n{indent}      version: {}\n",
            quoted(op),
            quoted(version)
        ));
    }
}

/// The gemspec, as YAML, that stands for `spec` in the GEM_HOME: its locked
/// name, version, platform and runtime dependencies, nothing to build and
/// nothing to run.
pub fn gemspec_yaml(spec: &Spec, builtin: Builtin) -> String {
    locked_identity_yaml(
        spec,
        &format!("Byru's built-in {} {}", builtin.name, builtin.version),
        &["lib".to_owned()],
        "bin",
        &[],
    )
}

/// The gemspec, as YAML, of the locked identity something else stands in
/// for (a built-in, or a Byru-native substitute, `gem_substitute`): the
/// locked name, version, platform and runtime dependencies, nothing to
/// build, and the stand-in's own require paths, `bindir` and executables.
pub fn locked_identity_yaml(
    spec: &Spec,
    summary: &str,
    require_paths: &[String],
    bindir: &str,
    executables: &[String],
) -> String {
    let list = |out: &mut String, key: &str, items: &[String]| {
        if items.is_empty() {
            out.push_str(&format!("{key}: []\n"));
        } else {
            out.push_str(&format!("{key}:\n"));
            for item in items {
                out.push_str(&format!("- {}\n", quoted(item)));
            }
        }
    };
    let mut out = String::from("--- !ruby/object:Gem::Specification\n");
    out.push_str(&format!("name: {}\n", quoted(&spec.name)));
    out.push_str(&format!(
        "version: !ruby/object:Gem::Version\n  version: {}\n",
        quoted(spec.version.as_str())
    ));
    out.push_str(&format!(
        "platform: {}\n",
        quoted(&spec.platform.to_string())
    ));
    out.push_str(&format!(
        "authors: []\nbindir: {}\ncert_chain: []\n",
        quoted(bindir)
    ));
    out.push_str("date: 1980-01-02 00:00:00.000000000 Z\n");
    if spec.dependencies.is_empty() {
        out.push_str("dependencies: []\n");
    } else {
        out.push_str("dependencies:\n");
        for (name, requirement) in &spec.dependencies {
            let list: Vec<(String, String)> = if requirement.requirements().is_empty() {
                vec![(">=".to_owned(), "0".to_owned())]
            } else {
                requirement
                    .requirements()
                    .iter()
                    .map(|(op, v)| (op.as_str().to_owned(), v.as_str().to_owned()))
                    .collect()
            };
            out.push_str(&format!(
                "- !ruby/object:Gem::Dependency\n  name: {}\n  requirement: ",
                quoted(name)
            ));
            requirement_yaml(&mut out, "    ", &list);
            out.push_str("  type: :runtime\n  prerelease: false\n  version_requirements: ");
            requirement_yaml(&mut out, "    ", &list);
        }
    }
    list(&mut out, "executables", executables);
    out.push_str("extensions: []\nextra_rdoc_files: []\nfiles: []\n");
    out.push_str("licenses: []\nmetadata: {}\n");
    list(&mut out, "require_paths", require_paths);
    let any = [(">=".to_owned(), "0".to_owned())];
    out.push_str("required_ruby_version: ");
    requirement_yaml(&mut out, "  ", &any);
    out.push_str("required_rubygems_version: ");
    requirement_yaml(&mut out, "  ", &any);
    out.push_str("requirements: []\nspecification_version: 4\n");
    out.push_str(&format!("summary: {}\ntest_files: []\n", quoted(summary)));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::gem_platform::GemPlatform;
    use crate::gem_requirement::Requirement;

    fn v(s: &str) -> Version {
        Version::new(s).unwrap()
    }

    #[test]
    fn skew_is_judged_on_major_then_minor() {
        assert_eq!(skew(&v("2.18.0"), &v("2.18.0")), Skew::Patch);
        assert_eq!(skew(&v("2.18.5"), &v("2.18.0")), Skew::Patch);
        assert_eq!(skew(&v("2.18"), &v("2.18.0")), Skew::Patch);
        assert_eq!(skew(&v("2.18.0.pre"), &v("2.18.0")), Skew::Patch);
        assert_eq!(skew(&v("2.19.0"), &v("2.18.0")), Skew::Minor);
        assert_eq!(skew(&v("2.17.9"), &v("2.18.0")), Skew::Minor);
        assert_eq!(skew(&v("2"), &v("2.18.0")), Skew::Minor);
        assert_eq!(skew(&v("3.0.0"), &v("2.18.0")), Skew::Major);
        assert_eq!(skew(&v("1.18.0"), &v("2.18.0")), Skew::Major);
    }

    #[test]
    fn only_the_listed_gems_are_built_ins() {
        let one = |name, locked| closest(name, &v(locked)).map(|b| b.version);
        assert_eq!(one("bigdecimal", "4.0.1"), Some("4.0.1"));
        assert_eq!(one("bigdecimal", "3.1.0"), Some("4.0.1"));
        assert_eq!(one("racc", "1.8.1"), None);
    }

    #[test]
    fn the_lock_picks_the_major_version_of_json() {
        let json = |locked| closest("json", &v(locked)).unwrap();
        assert_eq!(json("2.18.0").version, "2.18.0");
        assert_eq!(json("2.9.1").version, "2.18.0");
        assert_eq!(json("3.0.0.rc1").version, "3.3.2");
        assert_eq!(json("3.3.2").version, "3.3.2");
        assert!(json("3.3.2").packaged && !json("2.18.0").packaged);
        for (neither, nearest) in [("1.8.6", "2.18.0"), ("4.0.0", "3.3.2")] {
            assert_eq!(json(neither).version, nearest);
            assert_eq!(skew(&v(neither), &json(neither).version()), Skew::Major);
        }
    }

    #[test]
    fn the_gemspec_is_the_locked_identity_with_nothing_to_build() {
        let spec = Spec {
            name: "json".to_owned(),
            version: v("2.19.1"),
            platform: GemPlatform::Ruby,
            dependencies: vec![(
                "base64".to_owned(),
                Requirement::new(["~> 0.2", "!= 0.2.1"]).unwrap(),
            )],
            required_ruby_version: Requirement::default(),
            required_rubygems_version: Requirement::default(),
            checksum: None,
        };
        let yaml = gemspec_yaml(&spec, closest("json", &spec.version).unwrap());
        let loaded = crate::gem_spec::from_yaml(yaml.as_bytes()).unwrap();
        loaded.verify().unwrap();
        assert_eq!(loaded.full_name().unwrap(), "json-2.19.1");
        assert_eq!(loaded.require_paths().unwrap(), ["lib"]);
        assert!(loaded.extensions().unwrap().is_empty());
        assert!(loaded.executables().unwrap().is_empty());
        let ruby = loaded.to_ruby_for_cache().unwrap();
        assert!(ruby.contains("# stub: json 2.19.1 ruby lib\n"), "{ruby}");
        assert!(
            ruby.contains(
                "s.add_runtime_dependency(%q<base64>.freeze, [\"~> 0.2\".freeze, \"!= 0.2.1\".freeze])"
            ),
            "{ruby}"
        );
    }
}
