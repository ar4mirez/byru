use std::os::unix::fs::{MetadataExt as _, symlink};

use super::*;

/// A directory of the test's own in `under`, removed with it.
struct Dir(PathBuf);

impl Dir {
    fn new(under: &Path, name: &str) -> Dir {
        let dir = under.join(format!("byru-gem-dir-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        Dir(dir)
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn mode(path: &Path) -> u32 {
    fs::metadata(path).unwrap().permissions().mode() & 0o777
}

/// A store entry's `gem/`, with a file only its owner may read and no one
/// write, an executable that is not marked so, a symlink and a marker of its
/// own.
fn gem(store: &Path) -> PathBuf {
    let gem = store.join("one-1.0-ruby-abc/gem");
    fs::create_dir_all(gem.join("exe")).unwrap();
    fs::create_dir_all(gem.join("lib")).unwrap();
    fs::write(gem.join("exe/one"), "puts 1\n").unwrap();
    fs::write(gem.join("lib/one.rb"), "ONE = 1\n").unwrap();
    fs::write(gem.join("lib/empty.rb"), "").unwrap();
    symlink("one.rb", gem.join("lib/uno.rb")).unwrap();
    fs::write(gem.join(MARKER), "the gem's own\n").unwrap();
    for (file, mode) in [("lib/one.rb", 0o400), ("exe/one", 0o644), (MARKER, 0o444)] {
        fs::set_permissions(gem.join(file), fs::Permissions::from_mode(mode)).unwrap();
    }
    gem
}

fn copy(from: &Path, to: &Path) {
    copy_all(&[Copy {
        from: from.to_owned(),
        to: to.to_owned(),
        executables: vec![PathBuf::from("exe/one")],
    }])
    .unwrap();
}

fn is_a_copy(from: &Path, to: &Path) {
    let Found::Made(marker) = look(to).unwrap() else {
        panic!("{} has no marker", to.display());
    };
    assert_eq!(marker.entry, b"one-1.0-ruby-abc");
    assert_eq!(marker.from, from);
    for file in ["lib/one.rb", "exe/one", "lib/empty.rb"] {
        assert_eq!(
            fs::read(to.join(file)).unwrap(),
            fs::read(from.join(file)).unwrap()
        );
        let inode = |dir: &Path| {
            let meta = fs::metadata(dir.join(file)).unwrap();
            (meta.dev(), meta.ino())
        };
        assert_ne!(inode(to), inode(from), "{file} is not a hard link");
    }
    assert_eq!(mode(&to.join("lib/one.rb")), 0o400);
    assert_eq!(mode(&to.join("exe/one")), 0o755);
    assert_eq!(
        mode(&from.join("exe/one")),
        0o644,
        "the store's is as it was"
    );
    assert_eq!(
        fs::read_link(to.join("lib/uno.rb")).unwrap(),
        Path::new("one.rb")
    );
    assert_eq!(fs::read(from.join(MARKER)).unwrap(), b"the gem's own\n");
}

#[test]
fn a_copy_has_the_gems_files_modes_and_symlinks_and_a_marker() {
    let dir = Dir::new(&std::env::temp_dir(), "copy");
    let from = gem(&dir.0.join("store"));
    let to = dir.0.join("one-1.0");
    copy(&from, &to);
    is_a_copy(&from, &to);
    // It is removed as any other, read-only file and all.
    fs::remove_dir_all(&to).unwrap();
    assert_eq!(look(&to).unwrap(), Found::Nothing);
}

/// Between two filesystems nothing can be shared, by reflink or by hard
/// link, so the bytes are copied.
#[test]
#[cfg(target_os = "linux")]
fn a_gem_is_copied_where_blocks_cannot_be_shared() {
    let there = Path::new("/dev/shm");
    let here = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../target");
    let dev = |path: &Path| fs::metadata(path).map(|meta| meta.dev()).ok();
    if !here.is_dir() || dev(there).is_none() || dev(there) == dev(&here) {
        eprintln!("skipped: no second filesystem at {}", there.display());
        return;
    }
    let (store, home) = (Dir::new(&here, "store"), Dir::new(there, "home"));
    let from = gem(&fs::canonicalize(&store.0).unwrap());
    let to = home.0.join("one-1.0");
    copy(&from, &to);
    is_a_copy(&from, &to);
    assert!(
        unchanged(&to, &from),
        "but for the marker, which the gem has too"
    );
}

#[test]
fn a_copy_is_unchanged_until_something_in_it_is() {
    let dir = Dir::new(&std::env::temp_dir(), "unchanged");
    let from = gem(&dir.0.join("store"));
    fs::remove_file(from.join(MARKER)).unwrap();
    let to = dir.0.join("one-1.0");
    type Edit = (&'static str, fn(&Path));
    let edits: [Edit; 6] = [
        ("nothing", |_| {}),
        ("a file's text", |to| {
            fs::write(to.join("exe/one"), "puts 2\n").unwrap()
        }),
        ("a file more", |to| {
            fs::write(to.join("lib/two.rb"), "").unwrap()
        }),
        ("a file less", |to| {
            fs::remove_file(to.join("lib/empty.rb")).unwrap()
        }),
        ("a symlink's text", |to| {
            fs::remove_file(to.join("lib/uno.rb")).unwrap();
            symlink("empty.rb", to.join("lib/uno.rb")).unwrap();
        }),
        ("a file for a symlink", |to| {
            fs::remove_file(to.join("lib/uno.rb")).unwrap();
            fs::write(to.join("lib/uno.rb"), "ONE = 1\n").unwrap();
        }),
    ];
    for (what, edit) in edits {
        copy(&from, &to);
        edit(&to);
        assert_eq!(unchanged(&to, &from), what == "nothing", "{what}");
        fs::remove_dir_all(&to).unwrap();
    }
    copy(&from, &to);
    fs::remove_dir_all(&from).unwrap();
    assert!(!unchanged(&to, &from), "nothing to compare it with");
    // A built-in's stand-in has nothing in it to lose.
    let empty = dir.0.join("json-2.18.0");
    fs::create_dir_all(empty.join("lib")).unwrap();
    Marker::of(&from).write(&empty).unwrap();
    assert!(unchanged(&empty, &from));
    fs::write(empty.join("lib/mine.rb"), "").unwrap();
    assert!(!unchanged(&empty, &from));
}

#[test]
fn a_directory_is_byrus_only_with_a_marker_that_reads() {
    let dir = Dir::new(&std::env::temp_dir(), "look");
    let at = dir.0.join("one-1.0");
    fs::create_dir(&at).unwrap();
    assert_eq!(look(&at).unwrap(), Found::Foreign);
    for text in [
        "",
        "entry a\nfrom /b\n",
        "#\nentry a\n",
        "#\nentry a\nfrom /b",
    ] {
        fs::write(at.join(MARKER), text).unwrap();
        assert_eq!(look(&at).unwrap(), Found::Foreign, "{text:?}");
    }
    let marker = Marker::of(Path::new("/odd\nhome/store/git/repo-1/checkout"));
    marker.write(&at).unwrap();
    assert_eq!(marker.entry, b"repo-1");
    assert_eq!(look(&at).unwrap(), Found::Made(marker));
    fs::write(dir.0.join("file"), "").unwrap();
    assert_eq!(look(&dir.0.join("file")).unwrap(), Found::Foreign);
}

#[test]
fn a_lock_is_held_until_dropped() {
    let dir = Dir::new(&std::env::temp_dir(), "lock");
    let path = dir.0.join("lock");
    let held = lock(&path).unwrap();
    let (tell, told) = std::sync::mpsc::channel();
    std::thread::scope(|scope| {
        scope.spawn(|| {
            let _second = lock(&path).unwrap();
            tell.send(()).unwrap();
        });
        let wait = std::time::Duration::from_millis(100);
        assert!(told.recv_timeout(wait).is_err());
        drop(held);
        told.recv().unwrap();
    });
}
