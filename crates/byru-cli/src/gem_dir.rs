//! The directories Byru makes in a GEM_HOME: each a copy of what the store
//! has, marked as Byru's (docs/package-manager.md, "GEM_HOME").
//!
//! A gem's files are copied with [`std::fs::copy`], which shares the store's
//! blocks where the filesystem can (`copy_file_range` on Linux, which btrfs
//! and XFS answer with a reflink; `clonefile` on macOS) and writes them
//! anew where it cannot. Never a hard link: a gem edited in place, by `bundle
//! open` or by the gem itself, would change the store and every project.
//!
//! [`MARKER`], a file in the directory itself, says that Byru made it and
//! from which store entry. It is written before the directory is renamed
//! into place and goes wherever the directory goes, so the two never
//! disagree: a killed install leaves no directory without one, a project
//! copied or restored from a cache keeps its own, and `gem install`, which
//! removes a gem's directory before it unpacks into it, leaves none. A
//! directory without one is not Byru's, and is never replaced or removed.

use std::fs;
use std::io::{self, Read as _};
use std::os::unix::ffi::{OsStrExt as _, OsStringExt as _};
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

/// The file that marks a directory as Byru's.
pub const MARKER: &str = ".byru-gem";

/// What is at a place in a GEM_HOME where a gem's directory goes.
#[derive(Debug, PartialEq, Eq)]
pub enum Found {
    Nothing,
    /// A directory Byru made, by its marker.
    Made(Marker),
    /// A symlink, with its text.
    Link(PathBuf),
    /// Anything else: not Byru's.
    Foreign,
}

/// What [`MARKER`] says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Marker {
    /// The store entry's name, which ends in its checksum or revision.
    pub entry: Vec<u8>,
    /// The directory that was copied.
    pub from: PathBuf,
}

impl Marker {
    /// The marker of a copy of `from`: a store entry's `gem/` or `checkout/`,
    /// named by the entry, or a built-in's directory, named by itself.
    pub fn of(from: &Path) -> Marker {
        let from = std::path::absolute(from).unwrap_or_else(|_| from.to_owned());
        let inner = from
            .file_name()
            .is_some_and(|name| name == "gem" || name == "checkout");
        let named = if inner { from.parent() } else { Some(&*from) };
        let entry = named
            .and_then(Path::file_name)
            .unwrap_or_default()
            .as_bytes()
            .to_vec();
        Marker { entry, from }
    }

    fn write(&self, dir: &Path) -> io::Result<()> {
        let mut text =
            b"# Byru made this directory, and replaces or removes it. Without this file it does neither.\nentry "
                .to_vec();
        text.extend(&self.entry);
        text.extend(b"\nfrom ");
        text.extend(self.from.as_os_str().as_bytes());
        text.push(b'\n');
        // A gem may ship a file of this name, read-only.
        let path = dir.join(MARKER);
        match fs::remove_file(&path) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
            _ => fs::write(path, text),
        }
    }

    fn read(dir: &Path) -> io::Result<Option<Marker>> {
        let text = match fs::read(dir.join(MARKER)) {
            Ok(text) => text,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        // `from` is last and may hold any byte, a newline included.
        let parse = || {
            let rest = &text[text.iter().position(|&b| b == b'\n')? + 1..];
            let rest = rest.strip_prefix(b"entry ")?;
            let end = rest.iter().position(|&b| b == b'\n')?;
            let from = rest[end + 1..]
                .strip_prefix(b"from ")?
                .strip_suffix(b"\n")?;
            Some(Marker {
                entry: rest[..end].to_vec(),
                from: PathBuf::from(std::ffi::OsString::from_vec(from.to_vec())),
            })
        };
        Ok(parse())
    }
}

pub fn look(path: &Path) -> io::Result<Found> {
    let meta = match fs::symlink_metadata(path) {
        Ok(meta) => meta,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Found::Nothing),
        Err(e) => return Err(e),
    };
    if meta.is_symlink() {
        return fs::read_link(path).map(Found::Link);
    }
    if !meta.is_dir() {
        return Ok(Found::Foreign);
    }
    Ok(Marker::read(path)?.map_or(Found::Foreign, Found::Made))
}

/// One directory to make: a copy of `from` at `to`, where nothing is, with
/// `executables`, relative to it, made executable as
/// `Gem::Installer#generate_bin` makes them.
pub struct Copy {
    pub from: PathBuf,
    pub to: PathBuf,
    pub executables: Vec<PathBuf>,
}

/// Make every one of `copies`, on as many threads as there are CPUs. On an
/// error, which names the path it is about, what was made is left for the
/// caller to remove.
pub fn copy_all(copies: &[Copy]) -> Result<(), (PathBuf, io::Error)> {
    let next = AtomicUsize::new(0);
    let work = || -> Result<(), (PathBuf, io::Error)> {
        while let Some(copy) = copies.get(next.fetch_add(1, Ordering::Relaxed)) {
            copy_tree(&copy.from, &copy.to)?;
            for exe in &copy.executables {
                let path = copy.to.join(exe);
                make_executable(&path).map_err(|e| (path, e))?;
            }
            Marker::of(&copy.from)
                .write(&copy.to)
                .map_err(|e| (copy.to.join(MARKER), e))?;
        }
        Ok(())
    };
    let threads = std::thread::available_parallelism()
        .map_or(1, usize::from)
        .min(copies.len());
    std::thread::scope(|scope| {
        let workers: Vec<_> = (0..threads).map(|_| scope.spawn(work)).collect();
        workers
            .into_iter()
            .try_for_each(|worker| worker.join().expect("copying a gem panicked"))
    })
}

/// Copy the directory `from` to `to`, which it makes: files with their
/// permissions, symlinks as they are written, so one that stays inside the
/// gem stays inside the copy.
fn copy_tree(from: &Path, to: &Path) -> Result<(), (PathBuf, io::Error)> {
    let at = |path: &Path| {
        let path = path.to_owned();
        move |e| (path, e)
    };
    fs::create_dir(to).map_err(at(to))?;
    for entry in fs::read_dir(from).map_err(at(from))? {
        let entry = entry.map_err(at(from))?;
        let (source, dest) = (entry.path(), to.join(entry.file_name()));
        let kind = entry.file_type().map_err(at(&source))?;
        if kind.is_dir() {
            copy_tree(&source, &dest)?;
        } else if kind.is_symlink() {
            let target = fs::read_link(&source).map_err(at(&source))?;
            std::os::unix::fs::symlink(target, &dest).map_err(at(&dest))?;
        } else if kind.is_file() {
            fs::copy(&source, &dest).map_err(at(&dest))?;
        }
    }
    Ok(())
}

/// Give the file `path` leads to `0o111`, if it does not have it.
pub fn make_executable(path: &Path) -> io::Result<()> {
    let mode = fs::metadata(path)?.permissions().mode() & 0o7777;
    if mode & 0o111 != 0o111 {
        fs::set_permissions(path, fs::Permissions::from_mode(mode | 0o111))?;
    }
    Ok(())
}

/// Whether the directory `made` still holds what was copied from `from`,
/// but for its marker and permissions. One that cannot be compared, since
/// `from` is gone, is not known to, unless it holds no file at all, as a
/// built-in's does not.
pub fn unchanged(made: &Path, from: &Path) -> bool {
    same_tree(made, from, true).unwrap_or(false) || no_files(made, true).unwrap_or(false)
}

/// Whether there is nothing under `dir` but directories, and its marker.
fn no_files(dir: &Path, top: bool) -> io::Result<bool> {
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let none = if entry.file_type()?.is_dir() {
            no_files(&entry.path(), false)?
        } else {
            top && entry.file_name() == MARKER
        };
        if !none {
            return Ok(false);
        }
    }
    Ok(true)
}

fn same_tree(made: &Path, from: &Path, top: bool) -> io::Result<bool> {
    let names = |dir: &Path| -> io::Result<Vec<_>> {
        let mut names = Vec::new();
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            if !(top && entry.file_name() == MARKER) {
                names.push(entry.file_name());
            }
        }
        names.sort();
        Ok(names)
    };
    let entries = names(made)?;
    if entries != names(from)? {
        return Ok(false);
    }
    for name in entries {
        let (a, b) = (made.join(&name), from.join(&name));
        let (ma, mb) = (fs::symlink_metadata(&a)?, fs::symlink_metadata(&b)?);
        let same = if ma.is_dir() && mb.is_dir() {
            same_tree(&a, &b, false)?
        } else if ma.is_symlink() && mb.is_symlink() {
            fs::read_link(&a)? == fs::read_link(&b)?
        } else if ma.is_file() && mb.is_file() {
            ma.len() == mb.len() && same_file(&a, &b)?
        } else {
            false
        };
        if !same {
            return Ok(false);
        }
    }
    Ok(true)
}

fn same_file(a: &Path, b: &Path) -> io::Result<bool> {
    let (mut a, mut b) = (fs::File::open(a)?, fs::File::open(b)?);
    let (mut left, mut right) = (vec![0; 64 * 1024], Vec::with_capacity(64 * 1024));
    loop {
        let n = a.read(&mut left)?;
        right.clear();
        (&mut b).take(n.max(1) as u64).read_to_end(&mut right)?;
        if left[..n] != right[..] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
        }
    }
}

/// One install at a time in a GEM_HOME: held until dropped, and by no one
/// once its process is gone.
pub struct Lock(#[allow(dead_code)] Option<fs::File>);

/// Wait for `path`, a file kept for this, to be this process's alone. A
/// filesystem that has no locks is written to without one.
pub fn lock(path: &Path) -> io::Result<Lock> {
    let file = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)?;
    // The workspace's `rust-version` is older than `File::lock` (1.89), and
    // than the `let` chains this crate is written with (1.88).
    #[allow(clippy::incompatible_msrv)]
    let locked = file.lock();
    match locked {
        Ok(()) => Ok(Lock(Some(file))),
        Err(e)
            if e.kind() == io::ErrorKind::Unsupported || e.raw_os_error() == Some(libc::ENOLCK) =>
        {
            Ok(Lock(None))
        }
        Err(e) => Err(e),
    }
}

#[cfg(test)]
mod tests;
