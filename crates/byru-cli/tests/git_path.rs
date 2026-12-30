//! Git and path sources (#88, docs/package-manager.md, "Git and path
//! sources"), through `byru install`, `update` and `add`.
//!
//! Each test makes a git repository at test time from
//! `tests/fixtures/git_path/widget-<version>/` (widget, which depends on
//! shared), committed with a fixed identity and date as
//! `tests/fixtures/git_path/bundler.sh` commits it, and puts
//! `tests/fixtures/git_path/gadget/` beside the project as a path gem.
//! `shared` comes from the gems `tests/fixtures/update/build.sh` builds,
//! served on 127.0.0.1 with a compact index written from their checksums.
//! Every lockfile and Gemfile is compared, byte for byte, with what Bundler
//! 4.0.20 wrote for the same steps (`bundler.sh` records them in
//! `fixtures/git_path/bundler/`, the source, repository and revisions
//! spelled as placeholders).

use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::{MetadataExt as _, PermissionsExt as _, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::{Arc, Mutex};

use md5::Md5;
use sha2::{Digest as _, Sha256};

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/git_path")
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// A gem source on 127.0.0.1 serving `shared` 1.0.0 and 2.0.0: `GET` of
/// `/versions`, `/info/shared` and `/gems/<file>`, nothing more.
struct Server {
    url: String,
}

impl Server {
    fn start() -> Server {
        let gems = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/update/gems");
        let mut files: HashMap<String, Vec<u8>> = HashMap::new();
        let mut info = b"---\n".to_vec();
        let mut versions = Vec::new();
        for version in ["1.0.0", "2.0.0"] {
            let file = format!("shared-{version}.gem");
            let body = fs::read(gems.join(&file)).unwrap();
            info.extend(
                format!("{version} |checksum:{}\n", hex(&Sha256::digest(&body))).into_bytes(),
            );
            versions.push(version);
            files.insert(format!("/gems/{file}"), body);
        }
        let list = format!(
            "created_at: 2026-01-01T00:00:00Z\n---\nshared {} {}\n",
            versions.join(","),
            hex(&Md5::digest(&info))
        );
        files.insert("/info/shared".to_owned(), info);
        files.insert("/versions".to_owned(), list.into_bytes());
        let files = Arc::new(Mutex::new(files));
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
        let url = format!("http://{}", listener.local_addr().unwrap());
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let files = Arc::clone(&files);
                std::thread::spawn(move || serve(stream, &files));
            }
        });
        Server { url }
    }
}

fn serve(stream: TcpStream, files: &Mutex<HashMap<String, Vec<u8>>>) {
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    if reader.read_line(&mut line).unwrap_or(0) == 0 {
        return;
    }
    let path = line.split_whitespace().nth(1).unwrap_or("/").to_owned();
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
            break;
        }
    }
    let body = files.lock().unwrap().get(&path).cloned();
    let (status, body) = match body {
        Some(body) => ("200 OK", body),
        None => ("404 Not Found", b"not found".to_vec()),
    };
    let mut stream = stream;
    let _ = write!(
        stream,
        "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(&body);
}

/// Copy a directory tree, keeping each file's mode.
fn copy_dir(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap().flatten() {
        let dest = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_dir(&entry.path(), &dest);
        } else {
            fs::copy(entry.path(), &dest).unwrap();
        }
    }
}

/// `git` in `dir`, with the identity, date and environment `bundler.sh`
/// commits with; its standard output.
fn git(dir: &Path, args: &[&str], date: &str) -> String {
    let out = Command::new("git")
        .current_dir(dir)
        .args(args)
        .env("GIT_AUTHOR_NAME", "Byru")
        .env("GIT_AUTHOR_EMAIL", "byru@example.invalid")
        .env("GIT_COMMITTER_NAME", "Byru")
        .env("GIT_COMMITTER_EMAIL", "byru@example.invalid")
        .env("GIT_AUTHOR_DATE", date)
        .env("GIT_COMMITTER_DATE", date)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .output()
        .expect("git runs");
    assert!(
        out.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8_lossy(&out.stdout).into_owned()
}

/// A project with a git repository and a path gem beside it, a Byru home
/// of its own, and the server.
struct Sandbox {
    root: PathBuf,
    server: Server,
    revisions: Vec<String>,
}

impl Sandbox {
    fn new(name: &str) -> Sandbox {
        let root = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .join("git_path")
            .join(name);
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("project")).unwrap();
        fs::create_dir_all(root.join("repo")).unwrap();
        copy_dir(&fixtures().join("gadget"), &root.join("gadget"));
        Sandbox {
            root,
            server: Server::start(),
            revisions: Vec::new(),
        }
    }

    fn project(&self) -> PathBuf {
        self.root.join("project")
    }

    fn home(&self) -> PathBuf {
        self.root.join("home")
    }

    fn repo_url(&self) -> String {
        format!("file://{}", self.root.join("repo").display())
    }

    /// Commit `fixtures/git_path/<tree>/` over what the repository has, as
    /// `bundler.sh` does, and note its revision.
    fn commit(&mut self, tree: &str) -> String {
        let repo = self.root.join("repo");
        let date = format!("2026-01-0{}T00:00:00Z", self.revisions.len() + 1);
        if !repo.join(".git").exists() {
            git(
                &repo,
                &["-c", "init.defaultBranch=main", "init", "-q"],
                &date,
            );
        }
        git(&repo, &["rm", "-rq", "--ignore-unmatch", "."], &date);
        copy_dir(&fixtures().join(tree), &repo);
        git(&repo, &["add", "-A"], &date);
        git(
            &repo,
            &["-c", "commit.gpgsign=false", "commit", "-q", "-m", tree],
            &date,
        );
        let revision = git(&repo, &["rev-parse", "HEAD"], &date).trim().to_owned();
        self.revisions.push(revision.clone());
        revision
    }

    /// What Bundler wrote, `fixtures/git_path/bundler/<name>`, for this
    /// sandbox.
    fn bundlers(&self, name: &str) -> String {
        let mut text = fs::read_to_string(fixtures().join("bundler").join(name))
            .unwrap()
            .replace("@SOURCE@", &self.server.url)
            .replace("@REPO@", &self.repo_url());
        for (i, revision) in self.revisions.iter().enumerate() {
            text = text.replace(&format!("@REVISION_{}@", i + 1), revision);
        }
        // Bundler ran on x86_64-linux; its `PLATFORMS` names the local
        // platform beside `ruby`, sorted, so name this host's instead.
        let mut platforms = ["ruby".to_owned(), local_platform()];
        platforms.sort();
        text.replace(
            "PLATFORMS\n  ruby\n  x86_64-linux\n",
            &format!("PLATFORMS\n  {}\n  {}\n", platforms[0], platforms[1]),
        )
    }

    fn write(&self, name: &str, text: &str) {
        fs::write(self.project().join(name), text).unwrap();
    }

    fn read(&self, name: &str) -> String {
        fs::read_to_string(self.project().join(name)).unwrap()
    }

    fn try_read(&self, name: &str) -> Option<String> {
        fs::read_to_string(self.project().join(name)).ok()
    }

    fn byru_in(&self, dir: &Path, home: &Path, args: &[&str]) -> Output {
        let mut command = Command::new(BYRU);
        command.current_dir(dir).env("BYRU_HOME", home).args(args);
        for var in [
            "http_proxy",
            "HTTP_PROXY",
            "https_proxy",
            "HTTPS_PROXY",
            "all_proxy",
            "ALL_PROXY",
            "GEM_HOME",
            "GEM_PATH",
            "BUNDLE_GEMFILE",
            "BUNDLE_PATH",
            "BUNDLE_APP_CONFIG",
            "BUNDLE_FROZEN",
            "RUBYOPT",
            "RUBYLIB",
            "GIT_DIR",
            "GIT_WORK_TREE",
        ] {
            command.env_remove(var);
        }
        // A submodule from a `file:` URL, which git refuses unless told.
        command.env("GIT_ALLOW_PROTOCOL", "file:http:https");
        command.output().expect("byru runs")
    }

    fn byru(&self, args: &[&str]) -> Output {
        self.byru_in(&self.project(), &self.home(), args)
    }

    /// The Gemfile `bundler.sh` locks.
    fn gemfile(&self) {
        self.write("Gemfile", &self.bundlers("Gemfile"));
    }

    /// The GEM_HOME's `gems/`, each entry with its symlink's text, empty for
    /// a directory.
    fn linked(&self) -> Vec<(String, PathBuf)> {
        let mut names: Vec<(String, PathBuf)> =
            fs::read_dir(self.project().join(".byru/gem_home/gems"))
                .map(|dir| {
                    dir.flatten()
                        .map(|e| {
                            (
                                e.file_name().to_string_lossy().into_owned(),
                                fs::read_link(e.path()).unwrap_or_default(),
                            )
                        })
                        .collect()
                })
                .unwrap_or_default();
        names.sort();
        names
    }
}

/// This host as `Gem::Platform.local` spells it in a lockfile.
fn local_platform() -> String {
    let arch = std::env::consts::ARCH;
    match std::env::consts::OS {
        "linux" if cfg!(target_env = "musl") => format!("{arch}-linux-musl"),
        "linux" => format!("{arch}-linux"),
        "macos" => {
            let cpu = if arch == "aarch64" { "arm64" } else { arch };
            let out = Command::new("uname").arg("-r").output().unwrap();
            let release = String::from_utf8(out.stdout).unwrap();
            let major = release.trim().split('.').next().unwrap().to_owned();
            format!("{cpu}-darwin-{major}")
        }
        os => panic!("no lockfile platform for {arch}-{os}"),
    }
}

/// Its standard output, after checking it exited 0 and said nothing on
/// standard error.
fn ok(out: &Output, what: &str) -> String {
    assert!(
        out.status.success() && out.stderr.is_empty(),
        "{what} ({:?})\nstdout: {}\nstderr: {}",
        out.status.code(),
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8_lossy(&out.stdout).into_owned()
}

/// Its standard error, after checking it exited with `code`.
fn failed(out: &Output, code: i32, what: &str) -> String {
    let stderr = String::from_utf8_lossy(&out.stderr).into_owned();
    assert_eq!(
        out.status.code(),
        Some(code),
        "{what}\nstdout: {}\nstderr: {stderr}",
        String::from_utf8_lossy(&out.stdout)
    );
    stderr
}

#[test]
fn a_git_and_a_path_source_install_and_lock() {
    let mut sandbox = Sandbox::new("install");
    let revision = sandbox.commit("widget-1.0.0");
    sandbox.gemfile();
    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install"),
        "+ gadget 0.1.0\n+ shared 2.0.0\n+ widget 1.0.0\n"
    );
    // The lockfile Bundler wrote: the revision `main` is at, the path as
    // written, the rubygems gem the git gem depends on.
    assert_eq!(
        sandbox.read("Gemfile.lock"),
        sandbox.bundlers("installed.lock")
    );

    // The git gem is the checkout of its revision in the store, its
    // gemspec evaluated and serialized there as Bundler leaves it; the
    // GEM_HOME has the checkout where Bundler looks for it too.
    let checkout = sandbox
        .home()
        .join(format!("store/git/repo-{revision}/checkout"));
    let gadget = sandbox.root.join("gadget");
    let linked = sandbox.linked();
    let names: Vec<&str> = linked.iter().map(|(n, _)| n.as_str()).collect();
    assert_eq!(names, ["gadget-0.1.0", "shared-2.0.0", "widget-1.0.0"]);
    let copy = sandbox.project().join(format!(
        ".byru/gem_home/bundler/gems/repo-{}",
        &revision[..12]
    ));
    assert_eq!(
        linked[2].1,
        Path::new("../bundler/gems").join(copy.file_name().unwrap())
    );
    let gemspec = fs::read_to_string(checkout.join("widget.gemspec")).unwrap();
    assert!(
        gemspec.starts_with("# -*- encoding: utf-8 -*-\n# stub: widget 1.0.0 ruby lib\n"),
        "{gemspec}"
    );
    assert!(gemspec.contains("s.files = [\"lib/widget.rb\".freeze, \"lib/widget/version.rb\".freeze, \"widget.gemspec\".freeze]"), "{gemspec}");
    // A copy of it, a real directory as Bundler's own is, with its `.git`.
    assert!(!copy.is_symlink() && copy.join(".git").is_dir());
    let marker = fs::read_to_string(copy.join(".byru-gem")).unwrap();
    assert!(
        marker.ends_with(&format!("\nfrom {}\n", checkout.display())),
        "{marker}"
    );
    assert_eq!(
        fs::read_to_string(copy.join("widget.gemspec")).unwrap(),
        gemspec
    );
    // The path gem is read where it is: linked to its directory, and
    // nothing of it in the store.
    assert_eq!(linked[0].1, gadget);
    let stored: Vec<String> = fs::read_dir(sandbox.home().join("store/gems"))
        .unwrap()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    assert!(
        stored.iter().all(|s| s.starts_with("shared-")),
        "{stored:?}"
    );
    assert!(
        sandbox
            .project()
            .join(".byru/gem_home/bin/gadget")
            .is_file()
    );
    assert!(
        sandbox
            .project()
            .join(".byru/gem_home/specifications/widget-1.0.0.gemspec")
            .is_file()
    );

    // Both load through RubyGems, as any installed gem does.
    let script = "require \"widget\"; require \"gadget\"; puts Widget::VERSION, Gadget::NAME";
    assert_eq!(
        ok(&sandbox.byru(&["run", "-e", script]), "byru run"),
        "1.0.0\ngadget\n"
    );
    // A change to the path gem is there without an install.
    fs::write(
        gadget.join("lib/gadget.rb"),
        "module Gadget\n  NAME = \"changed in place\"\nend\n",
    )
    .unwrap();
    assert_eq!(
        ok(
            &sandbox.byru(&["run", "-e", "require \"gadget\"; puts Gadget::NAME"]),
            "byru run"
        ),
        "changed in place\n"
    );

    // Again: nothing to do, nothing written.
    let lock = sandbox.read("Gemfile.lock");
    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install again"),
        "Nothing to change\n"
    );
    assert_eq!(sandbox.read("Gemfile.lock"), lock);
    assert_eq!(
        ok(
            &sandbox.byru(&["install", "--frozen"]),
            "byru install --frozen"
        ),
        "Nothing to change\n"
    );
}

#[test]
fn a_locked_revision_is_kept_until_the_gem_is_updated() {
    let mut sandbox = Sandbox::new("revision");
    sandbox.commit("widget-1.0.0");
    sandbox.gemfile();
    ok(&sandbox.byru(&["install"]), "byru install");
    let installed = sandbox.bundlers("installed.lock");
    assert_eq!(sandbox.read("Gemfile.lock"), installed);

    // `main` moves on; the lockfile keeps its revision.
    let newer = sandbox.commit("widget-1.1.0");
    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install"),
        "Nothing to change\n"
    );
    assert_eq!(sandbox.read("Gemfile.lock"), installed);
    assert_eq!(sandbox.linked()[2].0, "widget-1.0.0");

    // Bundler's lockfile in another project, with a Byru home that has
    // never seen the repository: installed at the locked revision, though
    // `main` is past it, and left byte for byte as Bundler wrote it.
    let other = sandbox.root.join("other");
    fs::create_dir_all(&other).unwrap();
    fs::write(other.join("Gemfile"), sandbox.bundlers("Gemfile")).unwrap();
    fs::write(other.join("Gemfile.lock"), &installed).unwrap();
    let other_home = sandbox.root.join("other-home");
    assert_eq!(
        ok(
            &sandbox.byru_in(&other, &other_home, &["install", "--frozen"]),
            "byru install --frozen from Bundler's lockfile"
        ),
        "+ gadget 0.1.0\n+ shared 2.0.0\n+ widget 1.0.0\n"
    );
    assert_eq!(
        fs::read_to_string(other.join("Gemfile.lock")).unwrap(),
        installed
    );

    // `byru update widget` lets the revision go: `main`'s now, with the
    // version it has, and no warning, as the source is not the one it was
    // locked from.
    assert_eq!(
        ok(&sandbox.byru(&["update", "widget"]), "byru update widget"),
        "~ widget 1.0.0 -> 1.1.0\n"
    );
    let updated = sandbox.read("Gemfile.lock");
    assert_eq!(updated, sandbox.bundlers("updated.lock"));
    assert!(updated.contains(&newer));
    let script = "require \"widget\"; puts Widget::VERSION";
    assert_eq!(
        ok(&sandbox.byru(&["run", "-e", script]), "byru run"),
        "1.1.0\n"
    );
    // The old checkout is no longer where Bundler looks.
    let checkouts: Vec<String> =
        fs::read_dir(sandbox.project().join(".byru/gem_home/bundler/gems"))
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
    assert_eq!(checkouts, [format!("repo-{}", &newer[..12])]);
}

#[test]
fn a_changed_path_gemspec_is_read_again() {
    let mut sandbox = Sandbox::new("path");
    sandbox.commit("widget-1.0.0");
    sandbox.gemfile();
    ok(&sandbox.byru(&["install"]), "byru install");
    let gemspec = sandbox.root.join("gadget/gadget.gemspec");
    let text = fs::read_to_string(&gemspec).unwrap();
    fs::write(
        &gemspec,
        text.replace("s.version = \"0.1.0\"", "s.version = \"0.2.0\""),
    )
    .unwrap();

    // Frozen, the lockfile no longer holds the Gemfile: Bundler's words.
    let lock = sandbox.read("Gemfile.lock");
    let err = failed(
        &sandbox.byru(&["install", "--frozen"]),
        16,
        "byru install --frozen",
    );
    assert_eq!(
        err,
        "The gemspecs for path gems changed, but the lockfile can't be updated because frozen mode is set\n\n\
         Run `byru install` elsewhere and add the updated Gemfile.lock to version control.\n"
    );
    assert_eq!(sandbox.read("Gemfile.lock"), lock);

    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install"),
        "~ gadget 0.1.0 -> 0.2.0\n"
    );
    assert_eq!(
        sandbox.read("Gemfile.lock"),
        sandbox.bundlers("bumped.lock")
    );
}

#[test]
fn byru_add_takes_a_git_source() {
    let mut sandbox = Sandbox::new("add");
    sandbox.commit("widget-1.0.0");
    sandbox.commit("widget-1.1.0");
    sandbox.write("Gemfile", &format!("source \"{}\"\n", sandbox.server.url));
    assert_eq!(
        ok(
            &sandbox.byru(&["add", "widget", "--git", &sandbox.repo_url()]),
            "byru add --git"
        ),
        "+ shared 2.0.0\n+ widget 1.1.0\n"
    );
    assert_eq!(sandbox.read("Gemfile"), sandbox.bundlers("added.Gemfile"));
    assert_eq!(sandbox.read("Gemfile.lock"), sandbox.bundlers("added.lock"));
}

#[test]
fn a_source_that_cannot_be_read_writes_nothing() {
    let mut sandbox = Sandbox::new("refused");
    sandbox.commit("widget-1.0.0");
    let gemfile = format!("source \"{}\"\n", sandbox.server.url);
    sandbox.write("Gemfile", &gemfile);

    // A repository that is not there: git's error, and nothing written.
    let missing = format!("file://{}", sandbox.root.join("no-such-repo").display());
    let err = failed(
        &sandbox.byru(&["add", "widget", "--git", &missing]),
        1,
        "byru add of a missing repository",
    );
    assert!(
        err.starts_with("Git error: command `git clone --bare"),
        "{err}"
    );
    assert_eq!(sandbox.read("Gemfile"), gemfile);
    assert_eq!(sandbox.try_read("Gemfile.lock"), None);

    // A branch git would read as an option is refused before git runs.
    let marker = sandbox.root.join("pwned");
    sandbox.write(
        "Gemfile",
        &format!(
            "source \"{}\"\ngem \"widget\", git: \"{}\", branch: \"--upload-pack=touch {}\"\n",
            sandbox.server.url,
            sandbox.repo_url(),
            marker.display()
        ),
    );
    let err = failed(&sandbox.byru(&["install"]), 2, "an option for a branch");
    assert!(err.contains("starts with `-`"), "{err}");
    assert!(!marker.exists());
    assert_eq!(sandbox.try_read("Gemfile.lock"), None);

    // A gem the repository does not have.
    sandbox.write(
        "Gemfile",
        &format!(
            "source \"{}\"\ngem \"gizmo\", git: \"{}\"\n",
            sandbox.server.url,
            sandbox.repo_url()
        ),
    );
    let err = failed(&sandbox.byru(&["install"]), 1, "a gem the repository lacks");
    assert_eq!(
        err,
        format!(
            "Could not find gem 'gizmo' in {} (at {}).\n\n\
             The source does not contain any versions of 'gizmo'\n",
            sandbox.repo_url(),
            &sandbox.revisions[0][..7]
        )
    );
    assert_eq!(sandbox.try_read("Gemfile.lock"), None);

    // A path that is not there.
    sandbox.write(
        "Gemfile",
        &format!(
            "source \"{}\"\ngem \"gadget\", path: \"../nowhere\"\n",
            sandbox.server.url
        ),
    );
    let err = failed(&sandbox.byru(&["install"]), 1, "a missing path");
    assert_eq!(
        err,
        format!(
            "The path `{}` does not exist.\n",
            sandbox.root.join("nowhere").display()
        )
    );
}

#[test]
fn a_gemspec_gemfile_installs_its_gem_from_a_path_source() {
    let sandbox = Sandbox::new("gemspec");
    copy_dir(&fixtures().join("app"), &sandbox.project());
    sandbox.write(
        "Gemfile",
        &sandbox
            .read("Gemfile")
            .replace("@SOURCE@", &sandbox.server.url),
    );
    // The gem itself from `.`, and its development dependency with the
    // requirement its gemspec gives it.
    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install"),
        "+ app 0.3.0\n+ shared 1.0.0\n"
    );
    assert_eq!(
        sandbox.read("Gemfile.lock"),
        sandbox.bundlers("gemspec.lock")
    );
    let linked = sandbox.linked();
    assert_eq!(linked[0], ("app-0.3.0".to_owned(), sandbox.project()));
    assert_eq!(
        ok(
            &sandbox.byru(&["run", "-e", "require \"app\"; require \"shared\"; p App"]),
            "byru run"
        ),
        "App\n"
    );
    assert_eq!(
        ok(
            &sandbox.byru(&["install", "--frozen"]),
            "byru install --frozen"
        ),
        "Nothing to change\n"
    );
}

#[test]
fn a_gemfile_with_no_rubygems_source_installs_its_path_gem() {
    let sandbox = Sandbox::new("nosource");
    sandbox.write("Gemfile", "gem \"gadget\", path: \"../gadget\"\n");
    // Bundler locks it with a `GEM` section of no remote and no specs, and
    // reads no index.
    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install"),
        "+ gadget 0.1.0\n"
    );
    assert_eq!(
        sandbox.read("Gemfile.lock"),
        sandbox.bundlers("nosource.lock")
    );
    assert_eq!(
        ok(
            &sandbox.byru(&["run", "-e", "require \"gadget\"; puts Gadget::NAME"]),
            "byru run"
        ),
        "gadget\n"
    );
    assert_eq!(
        ok(
            &sandbox.byru(&["install", "--frozen"]),
            "byru install --frozen"
        ),
        "Nothing to change\n"
    );

    // A gem no source provides is not found, as Bundler words it.
    sandbox.write(
        "Gemfile",
        "gem \"gadget\", path: \"../gadget\"\ngem \"shared\"\n",
    );
    let err = failed(&sandbox.byru(&["install"]), 1, "a gem from no source");
    assert!(
        err.contains("Could not find gem 'shared' in locally installed gems."),
        "{err}"
    );
}

#[test]
fn a_path_gem_an_earlier_byru_linked_is_moved_bumped_and_removed() {
    let sandbox = Sandbox::new("earlier");
    let gem_home = sandbox.project().join(".byru/gem_home");
    let old = sandbox.root.join("gadget");
    let install = |gemfile: &str| {
        sandbox.write("Gemfile", gemfile);
        ok(&sandbox.byru(&["install"]), "byru install")
    };
    // The GEM_HOME as an earlier Byru left it: the same symlink, gemspec and
    // stub, and no record of them.
    let earlier = || {
        install("gem \"gadget\", path: \"../gadget\"\n");
        fs::remove_file(gem_home.join(".byru-links")).unwrap();
        assert_eq!(sandbox.linked(), [("gadget-0.1.0".to_owned(), old.clone())]);
        assert!(gem_home.join("bin/gadget").is_file());
    };
    let untouched = || {
        for file in ["lib/gadget.rb", "exe/gadget", "gadget.gemspec"] {
            assert_eq!(
                fs::read(old.join(file)).unwrap(),
                fs::read(fixtures().join("gadget").join(file)).unwrap(),
                "{file}"
            );
        }
    };

    let moved = sandbox.root.join("moved");
    copy_dir(&old, &moved);
    earlier();
    install("gem \"gadget\", path: \"../moved\"\n");
    assert_eq!(sandbox.linked(), [("gadget-0.1.0".to_owned(), moved)]);
    untouched();

    let bumped = sandbox.root.join("bumped");
    copy_dir(&old, &bumped);
    let gemspec = fs::read_to_string(bumped.join("gadget.gemspec")).unwrap();
    assert!(gemspec.contains("0.1.0"), "{gemspec}");
    fs::write(
        bumped.join("gadget.gemspec"),
        gemspec.replace("0.1.0", "0.2.0"),
    )
    .unwrap();
    earlier();
    install("gem \"gadget\", path: \"../bumped\"\n");
    assert_eq!(sandbox.linked(), [("gadget-0.2.0".to_owned(), bumped)]);
    assert!(
        !gem_home
            .join("specifications/gadget-0.1.0.gemspec")
            .exists()
    );
    assert!(gem_home.join("bin/gadget").is_file());
    untouched();

    earlier();
    install("");
    assert_eq!(sandbox.linked(), []);
    assert!(
        !gem_home
            .join("specifications/gadget-0.1.0.gemspec")
            .exists()
    );
    assert!(!gem_home.join("bin/gadget").exists());
    untouched();
}

/// A repository of two gems, `left/` and `right/`, each with an executable
/// not marked so, and a submodule at `shared/`.
fn two_gems(sandbox: &Sandbox) {
    const DATE: &str = "2026-01-01T00:00:00Z";
    let commit = |dir: &Path| {
        git(dir, &["add", "-A"], DATE);
        git(
            dir,
            &["-c", "commit.gpgsign=false", "commit", "-q", "-m", "gems"],
            DATE,
        );
    };
    let init = ["-c", "init.defaultBranch=main", "init", "-q"];
    let shared = sandbox.root.join("shared");
    fs::create_dir_all(&shared).unwrap();
    fs::write(shared.join("shared.txt"), "from the submodule\n").unwrap();
    git(&shared, &init, DATE);
    commit(&shared);
    let repo = sandbox.root.join("repo");
    git(&repo, &init, DATE);
    for name in ["left", "right"] {
        let dir = repo.join(name);
        fs::create_dir_all(dir.join("lib")).unwrap();
        fs::create_dir_all(dir.join("exe")).unwrap();
        fs::write(dir.join("exe").join(name), "puts 1\n").unwrap();
        fs::write(
            dir.join(format!("lib/{name}.rb")),
            format!("puts \"{name}\"\n"),
        )
        .unwrap();
        fs::write(
            dir.join(format!("{name}.gemspec")),
            format!(
                "Gem::Specification.new do |s|\n  s.name = \"{name}\"\n  s.version = \"1.0.0\"\n  \
                 s.summary = \"One of two\"\n  s.authors = [\"Byru\"]\n  \
                 s.files = [\"lib/{name}.rb\", \"exe/{name}\"]\n  s.bindir = \"exe\"\n  \
                 s.executables = [\"{name}\"]\nend\n"
            ),
        )
        .unwrap();
    }
    let url = format!("file://{}", shared.display());
    git(
        &repo,
        &[
            "-c",
            "protocol.file.allow=always",
            "submodule",
            "--quiet",
            "add",
            &url,
            "shared",
        ],
        DATE,
    );
    commit(&repo);
}

/// The one directory of `bundler/gems/`.
fn one_checkout(sandbox: &Sandbox) -> PathBuf {
    let dir = sandbox.project().join(".byru/gem_home/bundler/gems");
    let found: Vec<PathBuf> = fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect();
    assert_eq!(found.len(), 1, "{found:?}");
    assert!(!found[0].is_symlink());
    found[0].clone()
}

/// `left` and `right` are both in the one checkout, load and can be
/// executed, and another install leaves that checkout as it is.
fn both_gems_of_one_checkout(sandbox: &Sandbox, case: &str) {
    let copy = one_checkout(sandbox);
    let script = "require \"left\"; require \"right\"; \
                  puts $LOADED_FEATURES.grep(/(left|right)\\.rb$/).all? { |f| f.start_with?(Gem.dir) }";
    let both = || {
        assert_eq!(
            ok(&sandbox.byru(&["run", "-e", script]), case),
            "left\nright\ntrue\n"
        );
        for name in ["left", "right"] {
            let exe = copy.join(name).join("exe").join(name);
            let mode = fs::metadata(&exe).unwrap().permissions().mode();
            assert_eq!(mode & 0o111, 0o111, "{case}: {name}");
        }
    };
    both();
    let inode = fs::metadata(&copy).unwrap().ino();
    let lock = sandbox.read("Gemfile.lock");
    assert_eq!(ok(&sandbox.byru(&["install"]), case), "Nothing to change\n");
    assert_eq!(one_checkout(sandbox), copy);
    assert_eq!(fs::metadata(&copy).unwrap().ino(), inode, "{case}: copied");
    assert_eq!(sandbox.read("Gemfile.lock"), lock);
    both();
}

#[test]
fn two_globs_of_one_repository_share_a_checkout() {
    let sandbox = Sandbox::new("globs");
    two_gems(&sandbox);
    let repo = sandbox.repo_url();
    let line =
        |name: &str| format!("gem \"{name}\", git: \"{repo}\", glob: \"{name}/*.gemspec\"\n");
    let gemfile = line("left") + &line("right");
    sandbox.write("Gemfile", &gemfile);
    assert_eq!(
        ok(&sandbox.byru(&["install"]), "byru install"),
        "+ left 1.0.0\n+ right 1.0.0\n"
    );
    both_gems_of_one_checkout(&sandbox, "a fresh project");

    // As Byru left it before checkouts were copied.
    let gem_home = sandbox.project().join(".byru/gem_home");
    let copy = one_checkout(&sandbox);
    let stored = fs::read_dir(sandbox.home().join("store/git"))
        .unwrap()
        .map(|e| e.unwrap().path().join("checkout"))
        .find(|path| path.is_dir())
        .unwrap();
    fs::remove_dir_all(&copy).unwrap();
    symlink(&stored, &copy).unwrap();
    for name in ["left", "right"] {
        let link = gem_home.join(format!("gems/{name}-1.0.0"));
        fs::remove_file(&link).unwrap();
        symlink(stored.join(name), link).unwrap();
    }
    fs::remove_file(gem_home.join(".byru-links")).unwrap();
    ok(&sandbox.byru(&["install"]), "byru install over symlinks");
    both_gems_of_one_checkout(&sandbox, "a GEM_HOME of symlinks");

    // The second gem comes when the checkout is there already.
    fs::remove_dir_all(sandbox.project().join(".byru")).unwrap();
    fs::remove_file(sandbox.project().join("Gemfile.lock")).unwrap();
    sandbox.write("Gemfile", &line("left"));
    ok(&sandbox.byru(&["install"]), "byru install of one");
    sandbox.write("Gemfile", &gemfile);
    ok(&sandbox.byru(&["install"]), "byru install of the other");
    both_gems_of_one_checkout(&sandbox, "a gem added");
}

#[test]
fn a_source_with_submodules_shares_its_checkout_with_one_without() {
    let sandbox = Sandbox::new("submodules");
    two_gems(&sandbox);
    let repo = sandbox.repo_url();
    let with =
        format!("gem \"left\", git: \"{repo}\", glob: \"left/*.gemspec\", submodules: true\n");
    let without = format!("gem \"right\", git: \"{repo}\", glob: \"right/*.gemspec\"\n");
    for (case, gemfile) in [
        ("submodules first", format!("{with}{without}")),
        ("submodules last", format!("{without}{with}")),
    ] {
        let _ = fs::remove_dir_all(sandbox.project().join(".byru"));
        let _ = fs::remove_file(sandbox.project().join("Gemfile.lock"));
        sandbox.write("Gemfile", &gemfile);
        ok(&sandbox.byru(&["install"]), case);
        both_gems_of_one_checkout(&sandbox, case);
        assert_eq!(
            fs::read_to_string(one_checkout(&sandbox).join("shared/shared.txt")).unwrap(),
            "from the submodule\n",
            "{case}"
        );
    }
}
