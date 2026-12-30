//! A project's GEM_HOME, made from the global store (#82,
//! docs/package-manager.md, "GEM_HOME").
//!
//! `.byru/gem_home/` is laid out as `gem install --install-dir` lays one
//! out, so `Gem::Specification`, `Bundler.setup` and every gem-aware library
//! read it unchanged:
//!
//! ```text
//! build_info/ cache/ doc/ extensions/ plugins/   Gem.ensure_gem_subdirectories
//! gems/<full name>               a copy of the store entry's gem/ (gem_dir.rs),
//!                                or a symlink to a path gem's directory, or to
//!                                a git gem's in bundler/gems/ (#88)
//! specifications/<full name>.gemspec
//!                                a real file: Gem::Installer#write_spec's text
//! bin/<executable>               Gem::Installer#app_script_text, run by byru
//! bundler/gems/<base>-<rev>      a copy of a git source's checkout, where
//!                                Bundler looks for it
//! ruby/<ver>/, byru/<ver>/       where Bundler reads it (scope_view)
//! .byru-links, .byru-lock        the symlinks in gems/ Byru made; the lock an
//!                                install holds
//! ```
//!
//! A gem is a real directory, so `require`, which records a file under its
//! real path as CRuby does, records it under `Gem.path`.
//!
//! Linking is idempotent: what is already right is left alone (a warm
//! install writes nothing, and reads one small file per gem to know), and
//! what a previous link made for a gem no longer asked for is removed.
//! Nothing it did not make is touched: a directory is a link's when it has
//! its marker (`gem_dir::MARKER`), a symlink in `gems/` when `.byru-links` has
//! it, and nothing else is removed but the gemspec and stubs it wrote. A
//! marked directory goes with whatever was changed in it, as RubyGems and
//! Bundler remove one. Every directory, file and symlink is made beside its
//! place and renamed into it, so a reader never sees half of one, and
//! every directory is complete before the first is renamed. Every gem's
//! gemspec is read before anything is written, so a gem RubyGems would
//! refuse leaves the GEM_HOME as it was.
//!
//! A GEM_HOME from before gems were copied has symlinks for all its gems and
//! no `.byru-links`. Until a link that succeeds writes one, every symlink in
//! `gems/` is Byru's, as it was then, so a link stopped halfway is finished
//! by the next.
//!
//! A difference from `gem install`: `cache/` is left empty, since the store
//! does not keep the `.gem` once unpacked. And extensions are not built (`byru
//! install` puts the built-in gems in place of theirs, #83, and a listed gem's
//! Byru-native substitute in place of it, #112, each as a [`LocalLink`]).
//! `byru install` fails on a stored gem that has some
//! ([`unbuilt_extensions`], #898); elsewhere (`byru fetch --gem-home`, `byru
//! x`, a git or path gem) such a gem is linked with a warning, and RubyGems
//! will say its extensions are not built.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fmt;
use std::fs;
use std::io;
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Path, PathBuf};

use crate::gem_dir::{self, Found, Marker};
use crate::gem_spec;
use crate::gem_store::{self, GemId};

/// What a scope view links besides [`SUBDIRECTORIES`]: `bundler/`, where
/// Bundler looks for git checkouts (`Bundler.install_path`).
const BUNDLER_DIR: &str = "bundler";

/// `Gem::REPOSITORY_SUBDIRECTORIES`, which `gem install` makes in every
/// GEM_HOME, and `bin/`, where it puts the executables.
const SUBDIRECTORIES: [&str; 8] = [
    "bin",
    "build_info",
    "cache",
    "doc",
    "extensions",
    "gems",
    "plugins",
    "specifications",
];

/// Names a file or symlink is made under before it is renamed into place.
const TMP_PREFIX: &str = ".byru-tmp-";

/// The symlinks in `gems/` that Byru made, as JSON: each full name and the
/// symlink's text, or both texts while a link replaces one with the other.
const LINKS: &str = ".byru-links";

/// The file an install locks while it writes.
const LOCK: &str = ".byru-lock";

type Links = BTreeMap<String, BTreeSet<String>>;

#[derive(Debug)]
pub enum Error {
    /// The stored gemspec is one RubyGems would refuse to load.
    Spec {
        gem: String,
        message: String,
    },
    /// The store entry holds a different gem than the one asked for.
    Mismatch {
        gem: String,
        metadata: String,
    },
    /// Something Byru did not make is where a gem would go.
    Occupied(PathBuf),
    /// A git or path gem's gemspec is one RubyGems would refuse.
    Local {
        gem: String,
        message: String,
    },
    Io(PathBuf, io::Error),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Spec { gem, message } => write!(f, "{gem}: its gemspec: {message}"),
            Error::Mismatch { gem, metadata } => {
                write!(f, "{gem}: the stored gemspec is for {metadata}")
            }
            Error::Occupied(path) => write!(
                f,
                "{}: already there, and Byru did not make it, so it is not replaced; move it away to install",
                path.display()
            ),
            Error::Local { gem, message } => write!(f, "{gem}: {message}"),
            Error::Io(path, e) => write!(f, "{}: {e}", path.display()),
        }
    }
}

impl std::error::Error for Error {}

/// What linking one gem did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    /// Something was written: the gem, its gemspec or a bin stub.
    Linked,
    /// Everything was already in place.
    Current,
}

impl fmt::Display for Outcome {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Outcome::Linked => "linked",
            Outcome::Current => "current",
        })
    }
}

#[derive(Debug, Default)]
pub struct Report {
    /// Each gem asked for, by full name, in order.
    pub linked: Vec<(String, Outcome)>,
    /// Gems a previous link made that were not asked for this time.
    pub removed: Vec<String>,
    /// What RubyGems would warn about, and what Byru does not do yet.
    pub warnings: Vec<String>,
    /// Each gem's `full_require_paths`, as real paths, in order: what the
    /// require map lists (#66).
    pub require_dirs: Vec<PathBuf>,
    /// Each gem asked for, by name, with the executables it has a stub for,
    /// in order: what `byru x` chooses the one to run from.
    pub executables: Vec<(String, Vec<String>)>,
}

/// One gem ready to link: everything read and generated, nothing written.
struct Plan {
    full_name: String,
    place: Place,
    gemspec: String,
    stubs: Vec<(String, String)>,
}

/// What a gem or a checkout is in the GEM_HOME.
enum Place {
    /// A copy of the directory `from`, these files of it made executable.
    Copy {
        from: PathBuf,
        executables: Vec<PathBuf>,
    },
    /// A symlink with this text.
    Link(PathBuf),
}

/// A directory or symlink to put at `at`, and what is there now.
struct Change<'a> {
    at: PathBuf,
    place: &'a Place,
    found: Found,
}

/// A gem whose gemspec is given rather than read from a store entry: one of
/// a git or path source (#88), a built-in's stand-in (#83) or a substitute
/// (#112).
#[derive(Debug, Clone)]
pub struct LocalLink {
    pub full_name: String,
    pub name: String,
    /// The directory of its gemspec.
    pub gem_dir: PathBuf,
    /// Whether `gem_dir` is Byru's own and is copied. A path gem is read
    /// where it is, and a git gem in its checkout's copy.
    pub copied: bool,
    /// `to_ruby_for_cache`, written to `specifications/`.
    pub gemspec: String,
    pub require_paths: Vec<String>,
    pub bindir: Option<String>,
    pub executables: Vec<String>,
    pub extensions: Vec<String>,
}

/// The full name of each stored gem whose gemspec lists extensions: those
/// Byru does not build, so RubyGems would never activate the gem.
/// `byru install` fails on any (#898) before it links anything.
pub fn unbuilt_extensions(gems: &[(GemId, PathBuf)]) -> Result<Vec<String>, Error> {
    let mut unbuilt = Vec::new();
    for (id, entry) in gems {
        let spec = read_spec(id, entry)?;
        let extensions = spec.extensions().map_err(|message| Error::Spec {
            gem: id.full_name(),
            message,
        })?;
        if !extensions.is_empty() {
            unbuilt.push(id.full_name());
        }
    }
    Ok(unbuilt)
}

/// Put each stored gem, given with its store entry, into `home`, and remove
/// what an earlier link made for gems not given.
pub fn link(home: &Path, gems: &[(GemId, PathBuf)]) -> Result<Report, Error> {
    link_all(home, gems, &[], &[])
}

/// [`link`], with the gems of git and path sources, the built-ins and the
/// substitutes beside the stored ones, and each git source's checkout, given
/// with the name Bundler gives it (`<base name>-<12 digits of the revision>`,
/// `Source::Git#install_path`): it is copied to `bundler/gems/`, where
/// Bundler reading this GEM_HOME looks for the one it would have made, and
/// its gems are symlinks into the copy. A checkout Bundler itself made there
/// is left alone, and used. Sources that differ only in their glob, ref or
/// submodules have one name, and so one directory: the first checkout given
/// with it is the one copied. A path gem is read where it is, through a
/// symlink.
pub fn link_all(
    home: &Path,
    gems: &[(GemId, PathBuf)],
    local: &[LocalLink],
    checkouts: &[(String, PathBuf)],
) -> Result<Report, Error> {
    let mut report = Report::default();
    let mut plans = Vec::new();
    let gems_dir = home.join("gems");
    let checkouts_dir = home.join(BUNDLER_DIR).join("gems");
    for (id, entry) in gems {
        let spec = read_spec(id, entry)?;
        let gem = id.full_name();
        let spec_error = |message| Error::Spec {
            gem: gem.clone(),
            message,
        };
        spec.verify()
            .map_err(|e| spec_error(format!("RubyGems would refuse it: {e}")))?;
        let full_name = spec.full_name().map_err(spec_error)?;
        if full_name != gem {
            return Err(Error::Mismatch {
                gem,
                metadata: full_name,
            });
        }
        let gemspec = spec.to_ruby_for_cache().map_err(spec_error)?;
        let from = entry.join("gem");
        for path in spec.require_paths().map_err(spec_error)? {
            report
                .require_dirs
                .push(gems_dir.join(&full_name).join(path));
        }
        let name = spec.name().map_err(spec_error)?;
        let bindir = spec.bindir().map_err(spec_error)?;
        let listed = spec.executables().map_err(spec_error)?;
        let (stubs, executables) = stubs(&name, bindir.as_deref(), &listed, &from);
        report
            .executables
            .push((name, stubs.iter().map(|(exe, _)| exe.clone()).collect()));
        if !spec.extensions().map_err(spec_error)?.is_empty() {
            report.warnings.push(format!(
                "{full_name} has extensions, which Byru does not build: RubyGems will not activate it"
            ));
        }
        plans.push(Plan {
            full_name,
            place: Place::Copy { from, executables },
            gemspec,
            stubs,
        });
    }
    let mut names = HashSet::new();
    let copied_checkouts: Vec<(&str, Place)> = checkouts
        .iter()
        .filter(|(name, _)| names.insert(name.as_str()))
        .map(|(name, from)| {
            let place = Place::Copy {
                from: from.clone(),
                executables: Vec::new(),
            };
            (name.as_str(), place)
        })
        .collect();
    // The executables of the gems read through a symlink.
    let mut in_place = Vec::new();
    for gem in local {
        let (stubs, executables) = stubs(
            &gem.name,
            gem.bindir.as_deref(),
            &gem.executables,
            &gem.gem_dir,
        );
        let checkout = checkouts.iter().find_map(|(name, from)| {
            let inner = gem.gem_dir.strip_prefix(from).ok()?;
            Some(Path::new(name).join(inner))
        });
        let (place, real) = if gem.copied {
            let from = gem.gem_dir.clone();
            (
                Place::Copy { from, executables },
                gems_dir.join(&gem.full_name),
            )
        } else {
            let (link, real) = match checkout {
                // Relative, so the project can be moved.
                Some(path) => (
                    Path::new("..").join(BUNDLER_DIR).join("gems").join(&path),
                    checkouts_dir.join(path),
                ),
                None => (gem.gem_dir.clone(), gem.gem_dir.clone()),
            };
            in_place.extend(executables.iter().map(|exe| real.join(exe)));
            (Place::Link(link), real)
        };
        for path in &gem.require_paths {
            report.require_dirs.push(real.join(path));
        }
        report.executables.push((
            gem.name.clone(),
            stubs.iter().map(|(exe, _)| exe.clone()).collect(),
        ));
        if !gem.extensions.is_empty() {
            report.warnings.push(format!(
                "{} has extensions, which Byru does not build: RubyGems will not activate it",
                gem.full_name
            ));
        }
        if gem.gemspec.contains('\0') {
            return Err(Error::Local {
                gem: gem.full_name.clone(),
                message: "its gemspec has a NUL in it".to_owned(),
            });
        }
        plans.push(Plan {
            full_name: gem.full_name.clone(),
            place,
            gemspec: gem.gemspec.clone(),
            stubs,
        });
    }

    fs::create_dir_all(home).map_err(|e| Error::Io(home.to_owned(), e))?;
    let lock = home.join(LOCK);
    let _lock = gem_dir::lock(&lock).map_err(|e| Error::Io(lock, e))?;
    let links = read_links(home);
    let made_link = |name: &str, text: &Path| {
        links.as_ref().is_none_or(|links| {
            links
                .get(name)
                .is_some_and(|texts| texts.contains(&*text.to_string_lossy()))
        })
    };

    // What is not there yet, and whether it may go there, before anything
    // is made.
    let mut changes = Vec::new();
    for (name, place) in &copied_checkouts {
        let at = checkouts_dir.join(name);
        match change(at, name, place, |_, text| into_git_store(text)) {
            Ok(change) => changes.extend(change),
            // Bundler's own checkout of that revision.
            Err(Error::Occupied(_)) => {}
            Err(e) => return Err(e),
        }
    }
    for plan in &plans {
        let at = gems_dir.join(&plan.full_name);
        changes.extend(change(at, &plan.full_name, &plan.place, made_link)?);
    }

    sweep(home);
    for sub in SUBDIRECTORIES {
        let dir = home.join(sub);
        fs::create_dir_all(&dir).map_err(|e| Error::Io(dir.clone(), e))?;
        sweep(&dir);
    }
    if !checkouts.is_empty() {
        fs::create_dir_all(&checkouts_dir).map_err(|e| Error::Io(checkouts_dir.clone(), e))?;
    }
    sweep(&checkouts_dir);

    let mut seq = 0;
    let new_links: Links = plans
        .iter()
        .filter_map(|plan| match &plan.place {
            Place::Link(target) => {
                let text = target.to_string_lossy().into_owned();
                Some((plan.full_name.clone(), [text].into()))
            }
            Place::Copy { .. } => None,
        })
        .collect();
    // Before the symlinks are made, so each is known for Byru's whenever
    // this stops, the one replaced and the one that replaces it; those that
    // are gone are taken out at the end. With no record yet, every symlink
    // still is Byru's, and stays so until this is done.
    if let Some(links) = &links {
        let mut both = links.clone();
        for (name, texts) in &new_links {
            both.entry(name.clone()).or_default().extend(texts.clone());
        }
        write_links(home, &both, &mut seq)?;
    }
    put(&changes, &mut seq)?;
    for path in in_place {
        match gem_dir::make_executable(&path) {
            // Gone from a checkout's copy, which is the project's to edit.
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            made => made.map_err(|e| Error::Io(path, e))?,
        }
    }

    // A later gem's executable replaces an earlier one's, so only its stub
    // is written.
    let mut stub_owner: HashMap<&str, (&str, &str)> = HashMap::new();
    for plan in &plans {
        for (exe, text) in &plan.stubs {
            if let Some((other, _)) =
                stub_owner.insert(exe.as_str(), (plan.full_name.as_str(), text.as_str()))
                && other != plan.full_name
            {
                report.warnings.push(format!(
                    "bin/{exe}: {} and {other} both have it; {} wins",
                    plan.full_name, plan.full_name
                ));
            }
        }
    }
    let placed: HashSet<&Path> = changes.iter().map(|change| &*change.at).collect();
    let mut wanted: HashSet<String> = HashSet::new();
    for plan in &plans {
        let mut changed = placed.contains(&*gems_dir.join(&plan.full_name));
        let gemspec = home
            .join("specifications")
            .join(format!("{}.gemspec", plan.full_name));
        changed |= place_file(&gemspec, plan.gemspec.as_bytes(), None, &mut seq)?;
        for (exe, text) in &plan.stubs {
            if stub_owner[exe.as_str()].0 == plan.full_name {
                let stub = home.join("bin").join(exe);
                changed |= place_file(&stub, text.as_bytes(), Some(0o755), &mut seq)?;
            }
        }
        wanted.insert(plan.full_name.clone());
        let outcome = if changed {
            Outcome::Linked
        } else {
            Outcome::Current
        };
        report.linked.push((plan.full_name.clone(), outcome));
    }
    let stubs: HashMap<&str, &str> = stub_owner
        .into_iter()
        .map(|(exe, (_, text))| (exe, text))
        .collect();
    report.removed = prune(home, &wanted, &stubs, made_link, &mut seq)?;
    let names: HashSet<String> = checkouts.iter().map(|(name, _)| name.clone()).collect();
    for (_, at, found) in unwanted(&checkouts_dir, &names, |_, text| into_git_store(text))? {
        retire(&at, &found, &mut seq)?;
    }
    write_links(home, &new_links, &mut seq)?;
    Ok(report)
}

/// The bin stub of each of `executables` the gem in `gem_dir` has, and the
/// file it runs, relative to `gem_dir`. `Gem::Installer#generate_bin` skips
/// an executable the gem does not have.
fn stubs(
    name: &str,
    bindir: Option<&str>,
    executables: &[String],
    gem_dir: &Path,
) -> (Vec<(String, String)>, Vec<PathBuf>) {
    let mut stubs = Vec::new();
    let mut files = Vec::new();
    for exe in executables {
        let file = Path::new(bindir.unwrap_or_default()).join(exe);
        let path = gem_dir.join(&file);
        if path.exists() && inside(&path, gem_dir) {
            stubs.push((exe.clone(), app_script_text(byru_vm::ENGINE, name, exe)));
            files.push(file);
        }
    }
    (stubs, files)
}

/// What to do so that `at` is `place`: nothing when it is, and
/// [`Error::Occupied`] when something Byru did not make is there. `made_link`
/// says whether Byru made a symlink, by its name and text.
fn change<'a>(
    at: PathBuf,
    name: &str,
    place: &'a Place,
    made_link: impl Fn(&str, &Path) -> bool,
) -> Result<Option<Change<'a>>, Error> {
    let found = gem_dir::look(&at).map_err(|e| Error::Io(at.clone(), e))?;
    let current = match (&found, place) {
        (Found::Made(made), Place::Copy { from, .. }) => made.entry == Marker::of(from).entry,
        (Found::Link(text), Place::Link(target)) => text == target,
        _ => false,
    };
    if current {
        return Ok(None);
    }
    if !byrus(&found, name, made_link) && found != Found::Nothing {
        return Err(Error::Occupied(at));
    }
    Ok(Some(Change { at, place, found }))
}

/// Whether Byru made what is in the GEM_HOME under `name`: a directory with
/// a marker, or a symlink `made_link` answers for.
fn byrus(found: &Found, name: &str, made_link: impl Fn(&str, &Path) -> bool) -> bool {
    match found {
        Found::Nothing | Found::Foreign => false,
        Found::Made(_) => true,
        Found::Link(text) => made_link(name, text),
    }
}

/// Whether a symlink in `bundler/gems/` is Byru's, from before checkouts were
/// copied: it leads to one in a store.
fn into_git_store(text: &Path) -> bool {
    let parts: Vec<_> = text.components().map(|part| part.as_os_str()).collect();
    parts
        .windows(4)
        .any(|w| w[0] == "store" && w[1] == "git" && w[3] == "checkout")
}

/// Make every change: all the copies beside their places first, so one that
/// fails leaves the GEM_HOME as it was, then each into its place.
fn put(changes: &[Change<'_>], seq: &mut u64) -> Result<(), Error> {
    let staged: Vec<PathBuf> = changes.iter().map(|c| tmp_beside(&c.at, seq)).collect();
    let copies: Vec<gem_dir::Copy> = changes
        .iter()
        .zip(&staged)
        .filter_map(|(change, to)| match change.place {
            Place::Copy { from, executables } => Some(gem_dir::Copy {
                from: from.clone(),
                to: to.clone(),
                executables: executables.clone(),
            }),
            Place::Link(_) => None,
        })
        .collect();
    let made = gem_dir::copy_all(&copies)
        .map_err(|(path, e)| Error::Io(path, e))
        .and_then(|()| {
            for (change, staged) in changes.iter().zip(&staged) {
                if let Place::Link(target) = change.place {
                    std::os::unix::fs::symlink(target, staged)
                        .map_err(|e| Error::Io(staged.clone(), e))?;
                }
                retire(&change.at, &change.found, seq)?;
                fs::rename(staged, &change.at).map_err(|e| Error::Io(change.at.clone(), e))?;
            }
            Ok(())
        });
    if made.is_err() {
        for staged in &staged {
            gem_store::remove(staged);
        }
    }
    made
}

/// Remove what Byru made at `at`: a symlink, never what it leads to, or a
/// directory, renamed first so that no reader sees half of it.
fn retire(at: &Path, found: &Found, seq: &mut u64) -> Result<(), Error> {
    let io = |e| Error::Io(at.to_owned(), e);
    match found {
        Found::Nothing => Ok(()),
        Found::Link(_) => fs::remove_file(at).map_err(io),
        Found::Foreign => Err(Error::Occupied(at.to_owned())),
        Found::Made(_) => {
            let old = tmp_beside(at, seq);
            fs::rename(at, &old).map_err(io)?;
            gem_store::remove(&old);
            Ok(())
        }
    }
}

/// What Byru made in `dir` that is not `wanted`.
fn unwanted(
    dir: &Path,
    wanted: &HashSet<String>,
    made_link: impl Fn(&str, &Path) -> bool,
) -> Result<Vec<(String, PathBuf, Found)>, Error> {
    let entries = match fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(Error::Io(dir.to_owned(), e)),
    };
    let mut out = Vec::new();
    for entry in entries.flatten() {
        let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if wanted.contains(&name) || name.starts_with(TMP_PREFIX) {
            continue;
        }
        let at = entry.path();
        let found = gem_dir::look(&at).map_err(|e| Error::Io(at.clone(), e))?;
        if byrus(&found, &name, &made_link) {
            out.push((name, at, found));
        }
    }
    Ok(out)
}

/// [`LINKS`], `None` for a GEM_HOME no link has finished in since gems are
/// copied, and empty for one whose record cannot be read.
fn read_links(home: &Path) -> Option<Links> {
    match fs::read(home.join(LINKS)) {
        Ok(text) => Some(serde_json::from_slice(&text).unwrap_or_default()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        Err(_) => Some(Links::new()),
    }
}

fn write_links(home: &Path, links: &Links, seq: &mut u64) -> Result<(), Error> {
    let mut text = serde_json::to_vec_pretty(links).expect("strings are JSON");
    text.push(b'\n');
    place_file(&home.join(LINKS), &text, None, seq).map(|_| ())
}

/// Make `home` readable at `home/<scope>` too, as Bundler reads a
/// `BUNDLE_PATH` (docs/cli.md, "Bundler running on Byru"): Bundler's
/// `Settings::Path#path` is the path joined with `Bundler.ruby_scope`,
/// `<RUBY_ENGINE>/<RbConfig ruby_version>`, so `ruby/4.0.0` for CRuby and
/// `byru/4.0.0` on Byru, where the vendored Bundler is patched to read `home`
/// itself when it finds this view. Each of the GEM_HOME's
/// subdirectories gets a relative symlink there, `<scope>/gems` to
/// `../../gems` and so on, so every reader sees the one GEM_HOME and a
/// gem one of them installs the others see; a symlink to the scope's own
/// parent would make a cycle. A symlink already right is left alone, one
/// leading elsewhere is replaced, and anything else is kept, with a
/// warning: it is not Byru's to remove. The exception is `bin/` for
/// another engine, whose `bundle exec` puts it first on `PATH`: there it
/// is a directory of the stubs that engine's RubyGems writes (`engine_bin`),
/// so a gem's executable runs on the engine that execs it.
pub fn scope_view(home: &Path, scope: &str) -> Result<Vec<String>, Error> {
    let dir = home.join(scope);
    fs::create_dir_all(&dir).map_err(|e| Error::Io(dir.clone(), e))?;
    sweep(&dir);
    let up = "../".repeat(Path::new(scope).components().count());
    let engine = scope.split('/').next().unwrap_or(scope);
    let mut warnings = Vec::new();
    let mut seq = 0;
    fs::create_dir_all(home.join(BUNDLER_DIR)).map_err(|e| Error::Io(home.join(BUNDLER_DIR), e))?;
    for sub in SUBDIRECTORIES.iter().copied().chain([BUNDLER_DIR]) {
        let link = dir.join(sub);
        if sub == "bin" && engine != byru_vm::ENGINE {
            engine_bin(home, &link, engine, &mut seq)?;
            continue;
        }
        let target = PathBuf::from(format!("{up}{sub}"));
        match fs::symlink_metadata(&link) {
            Ok(meta) if meta.file_type().is_symlink() => {
                if fs::read_link(&link).is_ok_and(|current| current == target) {
                    continue;
                }
            }
            Ok(_) => {
                warnings.push(format!(
                    "{}: already there, and not Byru's; Bundler reading {scope} will not see the gems Byru installs",
                    link.display()
                ));
                continue;
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(Error::Io(link, e)),
        }
        let tmp = tmp_beside(&link, &mut seq);
        std::os::unix::fs::symlink(&target, &tmp).map_err(|e| Error::Io(tmp.clone(), e))?;
        fs::rename(&tmp, &link).map_err(|e| {
            let _ = fs::remove_file(&tmp);
            Error::Io(link.clone(), e)
        })?;
    }
    Ok(warnings)
}

/// Make `bin` hold, for each stub a link wrote in `home/bin/`, the stub
/// RubyGems writes on the engine whose `ruby_install_name` is `ruby_name`:
/// a stub of `ruby_name`'s whose executable `home/bin/` no longer has is
/// removed once its gem is gone from the GEM_HOME. A stub of a gem still
/// there, such as one that engine's own `bundle install` put there, and
/// other files are left alone.
fn engine_bin(home: &Path, bin: &Path, ruby_name: &str, seq: &mut u64) -> Result<(), Error> {
    if fs::symlink_metadata(bin).is_ok_and(|m| m.file_type().is_symlink()) {
        fs::remove_file(bin).map_err(|e| Error::Io(bin.to_owned(), e))?;
    }
    fs::create_dir_all(bin).map_err(|e| Error::Io(bin.to_owned(), e))?;
    sweep(bin);
    let home_bin = home.join("bin");
    let mut wanted = HashSet::new();
    for entry in fs::read_dir(&home_bin)
        .map_err(|e| Error::Io(home_bin.clone(), e))?
        .flatten()
    {
        let Some(exe) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        let Some(name) = fs::read_to_string(entry.path())
            .ok()
            .and_then(|text| stub_gem(&text, byru_vm::ENGINE, &exe))
        else {
            continue;
        };
        let text = app_script_text(ruby_name, &name, &exe);
        place_file(&bin.join(&exe), text.as_bytes(), Some(0o755), seq)?;
        wanted.insert(exe);
    }
    for entry in fs::read_dir(bin)
        .map_err(|e| Error::Io(bin.to_owned(), e))?
        .flatten()
    {
        let Some(exe) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if !wanted.contains(&exe)
            && fs::read_to_string(entry.path()).is_ok_and(|text| {
                stub_gem(&text, ruby_name, &exe).is_some_and(|name| !installed(home, &name))
            })
        {
            let path = entry.path();
            fs::remove_file(&path).map_err(|e| Error::Io(path, e))?;
        }
    }
    Ok(())
}

/// Whether `home/specifications/` has a gemspec of a version of the gem
/// `name`: `<name>-<version>[-<platform>].gemspec`.
fn installed(home: &Path, name: &str) -> bool {
    let prefix = format!("{name}-");
    fs::read_dir(home.join("specifications")).is_ok_and(|entries| {
        entries.flatten().any(|entry| {
            entry.file_name().to_str().is_some_and(|file| {
                file.ends_with(".gemspec")
                    && file
                        .strip_prefix(&prefix)
                        .is_some_and(|rest| rest.starts_with(|c: char| c.is_ascii_digit()))
            })
        })
    })
}

/// The gem whose `exe` the stub `text` runs, when `text` is the stub
/// `app_script_text` writes for it and `ruby_name`.
pub(crate) fn stub_gem(text: &str, ruby_name: &str, exe: &str) -> Option<String> {
    let name = text
        .split_once("# The application '")?
        .1
        .split_once("' is installed")?
        .0;
    (app_script_text(ruby_name, name, exe) == text).then(|| name.to_owned())
}

fn read_spec(id: &GemId, entry: &Path) -> Result<gem_spec::Spec, Error> {
    let path = entry.join("metadata");
    let yaml = fs::read(&path).map_err(|e| Error::Io(path, e))?;
    gem_spec::from_yaml(&yaml).map_err(|message| Error::Spec {
        gem: id.full_name(),
        message,
    })
}

/// Whether `path` leads, through any symlinks, to somewhere inside `dir`.
fn inside(path: &Path, dir: &Path) -> bool {
    match (fs::canonicalize(path), fs::canonicalize(dir)) {
        (Ok(p), Ok(d)) => p.starts_with(&d) && p != d,
        _ => false,
    }
}

/// The bin stub `Gem::Installer#app_script_text` writes for `exe` of the gem
/// `name`, with `--env-shebang`'s first line naming `ruby_name`,
/// `RbConfig::CONFIG["ruby_install_name"]`: `byru` on Byru (docs/cli.md),
/// `ruby` on CRuby.
pub fn app_script_text(ruby_name: &str, name: &str, exe: &str) -> String {
    let escaped: String = exe
        .chars()
        .flat_map(|c| match c {
            '\\' | '\'' => vec!['\\', c],
            c => vec![c],
        })
        .collect();
    let gemdeps_load = if name == "bundler" {
        ""
    } else {
        "\nGem.use_gemdeps\n"
    };
    let explicit_version_requirement = if name == "bundler" {
        "version = str\nENV['BUNDLER_VERSION'] = str\n"
    } else {
        "version = str"
    };
    format!(
        "#!/usr/bin/env {ruby_name}
#
# This file was generated by RubyGems.
#
# The application '{name}' is installed as part of a gem, and
# this file is here to facilitate running it.
#

require 'rubygems'
{gemdeps_load}
version = \">= 0.a\"

str = ARGV.first
if str
  str = str.b[/\\A_(.*)_\\z/, 1]
  if str and Gem::Version.correct?(str)
    {explicit_version_requirement}
    ARGV.shift
  end
end

if Gem.respond_to?(:activate_and_load_bin_path)
  Gem.activate_and_load_bin_path('{name}', '{escaped}', version)
else
  load Gem.activate_bin_path('{name}', '{escaped}', version)
end
"
    )
}

/// A name beside `path` to make its replacement under: the pid keeps it
/// apart from other runs, and `seq`, owned by the caller's `link`, apart
/// from the other temporaries of this one.
fn tmp_beside(path: &Path, seq: &mut u64) -> PathBuf {
    let n = *seq;
    *seq += 1;
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    path.with_file_name(format!("{TMP_PREFIX}{}-{n}-{name}", std::process::id()))
}

/// Make `path` a file holding `contents` (with `mode`, else the umask's),
/// unless it already is one.
fn place_file(
    path: &Path,
    contents: &[u8],
    mode: Option<u32>,
    seq: &mut u64,
) -> Result<bool, Error> {
    if let Ok(meta) = fs::symlink_metadata(path)
        && meta.is_file()
        && mode.is_none_or(|m| meta.permissions().mode() & 0o7777 == m)
        && fs::read(path).is_ok_and(|current| current == contents)
    {
        return Ok(false);
    }
    if fs::symlink_metadata(path).is_ok_and(|m| m.is_dir()) {
        return Err(Error::Occupied(path.to_owned()));
    }
    let tmp = tmp_beside(path, seq);
    let written = fs::write(&tmp, contents).and_then(|()| match mode {
        Some(mode) => fs::set_permissions(&tmp, fs::Permissions::from_mode(mode)),
        None => Ok(()),
    });
    if let Err(e) = written.and_then(|()| fs::rename(&tmp, path)) {
        let _ = fs::remove_file(&tmp);
        return Err(Error::Io(path.to_owned(), e));
    }
    Ok(true)
}

/// Remove what a `byru` that is no longer running left half made in `dir`.
fn sweep(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let me = std::process::id();
    for entry in entries.flatten() {
        let name = entry.file_name();
        let pid = name
            .to_str()
            .and_then(|n| n.strip_prefix(TMP_PREFIX))
            .and_then(|n| n.split('-').next())
            .and_then(|p| p.parse::<u32>().ok());
        if let Some(pid) = pid
            && pid != me
            && !gem_store::running(pid)
        {
            gem_store::remove(&entry.path());
        }
    }
}

/// Remove each gem an earlier link made that is not `wanted`: its gemspec,
/// the bin stubs a link wrote for it, when they are still the ones a link
/// writes and no gem the GEM_HOME still has owns them, and last its directory
/// or symlink, so one stopped halfway is still known for Byru's. Returns
/// their full names, sorted.
fn prune(
    home: &Path,
    wanted: &HashSet<String>,
    stubs: &HashMap<&str, &str>,
    made_link: impl Fn(&str, &Path) -> bool,
    seq: &mut u64,
) -> Result<Vec<String>, Error> {
    let gone = unwanted(&home.join("gems"), wanted, made_link)?;
    for (full_name, ..) in &gone {
        let gemspec = home
            .join("specifications")
            .join(format!("{full_name}.gemspec"));
        match fs::remove_file(&gemspec) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(Error::Io(gemspec, e)),
        }
    }
    // A stub a link wrote whose gem the GEM_HOME no longer has.
    if !gone.is_empty() {
        let bin = home.join("bin");
        for entry in fs::read_dir(&bin)
            .map_err(|e| Error::Io(bin.clone(), e))?
            .flatten()
        {
            let Some(exe) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            if stubs.contains_key(exe.as_str()) {
                continue;
            }
            let orphan = fs::read_to_string(entry.path()).is_ok_and(|text| {
                stub_gem(&text, byru_vm::ENGINE, &exe).is_some_and(|name| !installed(home, &name))
            });
            if orphan {
                let _ = fs::remove_file(entry.path());
            }
        }
    }
    let mut removed = Vec::new();
    for (full_name, at, found) in gone {
        retire(&at, &found, seq)?;
        removed.push(full_name);
    }
    removed.sort();
    Ok(removed)
}

#[cfg(test)]
mod tests;
