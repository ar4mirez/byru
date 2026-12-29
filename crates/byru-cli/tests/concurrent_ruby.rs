//! The concurrent-ruby-rosicler gem (#130, docs/package-manager.md, section 6,
//! step 2), end to end: `gems/concurrent-ruby-rosicler/build.rb`, run by
//! `rosicler`, packages `concurrent-ruby-rosicler-1.3.8.1.gem`, pure Ruby and
//! so of platform `ruby`; a source on 127.0.0.1 serves it beside
//! rubygems.org's own index lines and `.gem`s for
//! `fixtures/concurrent-ruby/app`, whose `Gemfile.lock` is the one Bundler
//! 4.0.20 wrote, locking upstream `concurrent-ruby 1.3.8` and the RSpec that
//! runs its specs. `rosicler install --frozen`, with `concurrent-ruby` on the
//! list of substitutes (`ROSICLER_SUBSTITUTES`, as Rosicler's own list holds no
//! name until the project owns it on rubygems.org), installs the gem in
//! concurrent-ruby's place, upstream's never fetched and the lockfile left
//! byte for byte as Bundler wrote it.
//!
//! Then `fixtures/concurrent-ruby/surface.rb`, which starts with the map
//! whose default block uses the map, prints the same as CRuby with upstream
//! concurrent-ruby 1.3.8 printed (`surface.txt`), and concurrent-ruby's own
//! specs of the parts the gem patches, vendored in
//! `fixtures/concurrent-ruby/app/spec`
//! (`gems/concurrent-ruby-rosicler/vendor.sh`), pass on it under rspec-core
//! 3.13.7, installed from the same source.
//!
//! And stock RubyGems and Bundler against the same source, when
//! `ROSICLER_CRUBY_BUNDLER` says CRuby 4.0's are on `PATH` (CI's Linux leg):
//! they never ask for `concurrent-ruby-rosicler`, which the source lists.
//!
//! Nothing touches the network.

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::{Arc, Mutex};

use md5::Md5;
use sha2::{Digest, Sha256};

const ROSICLER: &str = env!("CARGO_BIN_EXE_rosicler");
const RUBYGEMS: &str = "https://rubygems.org";

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
}

fn fixture() -> PathBuf {
    fixtures().join("concurrent-ruby")
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Scrub what would change where gems come from or go, or reach a proxy.
fn scrubbed(mut command: Command) -> Command {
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
        "SPEC_OPTS",
        "ROSICLER_SUBSTITUTES",
    ] {
        command.env_remove(var);
    }
    command
}

fn ok(out: &Output, what: &str) -> String {
    assert!(
        out.status.success(),
        "{what} failed ({:?})\nstdout: {}\nstderr: {}",
        out.status.code(),
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8(out.stdout.clone()).unwrap()
}

/// `build.rb`, run by this `rosicler`, into `root`: the path of the `.gem` it
/// writes.
fn build_gem(root: &Path) -> PathBuf {
    let out = root.join("gem");
    let _ = fs::remove_dir_all(&out);
    fs::create_dir_all(&out).unwrap();
    let script =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../gems/concurrent-ruby-rosicler/build.rb");
    let mut command = scrubbed(Command::new(ROSICLER));
    command
        .current_dir(root)
        .env("ROSICLER_HOME", root.join("home"))
        .arg("run")
        .arg(&script)
        .arg("--out")
        .arg(&out);
    let printed = ok(&command.output().expect("rosicler runs"), "build.rb");
    let gem = PathBuf::from(printed.lines().last().expect("build.rb names the gem"));
    assert_eq!(
        gem,
        out.join("concurrent-ruby-rosicler-1.3.8.1.gem"),
        "{printed}"
    );
    gem
}

/// rubygems.org as `fixtures/concurrent-ruby/index` has it, plus concurrent-ruby-rosicler:
/// `/versions` with its line added, `/info/concurrent-ruby-rosicler` the one build
/// `build_gem` made, and `/gems/` that build and the RSpec `.gem`s in
/// `fixtures/install/gems`. Records every path asked for.
struct Source {
    url: String,
    asked: Arc<Mutex<Vec<String>>>,
}

impl Source {
    fn start(gem: &Path) -> Source {
        let bytes = fs::read(gem).unwrap();
        let info = format!(
            "---\n1.3.8.1 |checksum:{},ruby:>= 2.3\n",
            hex(&Sha256::digest(&bytes))
        );
        let versions = format!(
            "{}concurrent-ruby-rosicler 1.3.8.1 {}\n",
            fs::read_to_string(fixture().join("index/versions")).unwrap(),
            hex(&Md5::digest(info.as_bytes()))
        );
        let gem_name = gem.file_name().unwrap().to_string_lossy().into_owned();
        let files = Arc::new((versions, info, gem_name, bytes));

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let asked = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&asked);
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let (log, files) = (Arc::clone(&log), Arc::clone(&files));
                std::thread::spawn(move || {
                    let (versions, info, gem_name, gem) = &*files;
                    serve(stream, &log, |path| match path {
                        "versions" => Some(versions.clone().into_bytes()),
                        "info/concurrent-ruby-rosicler" => Some(info.clone().into_bytes()),
                        _ => match path.strip_prefix("gems/") {
                            Some(name) if name == gem_name => Some(gem.clone()),
                            Some(name) => fs::read(fixtures().join("install/gems").join(name)).ok(),
                            None => fs::read(fixture().join("index").join(path)).ok(),
                        },
                    })
                });
            }
        });
        Source { url, asked }
    }

    fn asked(&self) -> Vec<String> {
        self.asked.lock().unwrap().clone()
    }
}

fn serve(stream: TcpStream, asked: &Mutex<Vec<String>>, file: impl Fn(&str) -> Option<Vec<u8>>) {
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
    asked.lock().unwrap().push(path.clone());
    let body = path
        .strip_prefix('/')
        .filter(|p| !p.split('/').any(|part| part == ".." || part.is_empty()))
        .and_then(file);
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

/// `from` copied into `to`, directories and all.
fn copy_tree(from: &Path, to: &Path, edit: &dyn Fn(String) -> String) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap().flatten() {
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_tree(&entry.path(), &target, edit);
        } else {
            fs::write(&target, edit(fs::read_to_string(entry.path()).unwrap())).unwrap();
        }
    }
}

/// A scratch directory for one test: the gem's build, and a copy of
/// `fixtures/concurrent-ruby/app` with a Rosicler home of its own.
struct Sandbox {
    root: PathBuf,
}

impl Sandbox {
    fn new(name: &str) -> Sandbox {
        let root = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .join("concurrent-ruby")
            .join(name);
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("project")).unwrap();
        Sandbox { root }
    }

    /// The app, its `spec/` included, rubygems.org replaced by `source`.
    fn copy_app(&self, source: &Source) {
        copy_tree(&fixture().join("app"), &self.project(), &|text| {
            text.replace(RUBYGEMS, &source.url)
        });
    }

    fn project(&self) -> PathBuf {
        self.root.join("project")
    }

    fn write(&self, name: &str, text: &str) {
        fs::write(self.project().join(name), text).unwrap();
    }

    fn read(&self, name: &str) -> String {
        fs::read_to_string(self.project().join(name)).unwrap()
    }

    fn command(&self, program: &str) -> Command {
        let mut command = scrubbed(Command::new(program));
        command
            .current_dir(self.project())
            .env("ROSICLER_HOME", self.root.join("home"));
        command
    }

    fn rosicler(&self) -> Command {
        self.command(ROSICLER)
    }

    /// `rosicler install --frozen` with concurrent-ruby on the list of substitutes.
    fn install(&self) -> Output {
        self.rosicler()
            .args(["install", "--frozen"])
            .env("ROSICLER_SUBSTITUTES", "concurrent-ruby")
            .output()
            .expect("rosicler runs")
    }
}

/// Build the gem, serve it, and install the app with it in concurrent-ruby's
/// place, checking the install did what substitution says; the sandbox, the
/// source, and the lockfile as Bundler wrote it.
fn installed(name: &str) -> (Sandbox, Source, String) {
    let sandbox = Sandbox::new(name);
    let gem = build_gem(&sandbox.root);
    let source = Source::start(&gem);
    sandbox.copy_app(&source);
    let lock = sandbox.read("Gemfile.lock");
    // Bundler's lockfile: upstream concurrent-ruby, nothing of Rosicler's.
    assert!(lock.contains("    concurrent-ruby (1.3.8)\n"), "{lock}");
    assert!(!lock.contains("rosicler"), "{lock}");

    let out = sandbox.install();
    // The output names the locked gem, as for any other.
    assert_eq!(
        ok(&out, "rosicler install --frozen"),
        "+ concurrent-ruby 1.3.8\n+ diff-lcs 1.6.2\n+ rspec-core 3.13.7\n\
         + rspec-expectations 3.13.6\n+ rspec-mocks 3.13.9\n+ rspec-support 3.13.8\n"
    );
    assert_eq!(String::from_utf8_lossy(&out.stderr), "");
    assert_eq!(sandbox.read("Gemfile.lock"), lock, "the lockfile changed");
    assert_eq!(
        sandbox.read(".rosicler/substitutions.json"),
        r#"{
  "substitutions": [
    {
      "kind": "native",
      "name": "concurrent-ruby",
      "platform": "ruby",
      "substitute": "concurrent-ruby-rosicler",
      "substitute_platform": "ruby",
      "substitute_version": "1.3.8.1",
      "version": "1.3.8"
    }
  ]
}
"#
    );
    // Upstream's gem was never fetched; the substitute was, once.
    let gems: Vec<String> = source
        .asked()
        .into_iter()
        .filter(|p| p.starts_with("/gems/concurrent-ruby"))
        .collect();
    assert_eq!(
        gems,
        ["/gems/concurrent-ruby-rosicler-1.3.8.1.gem"],
        "{:?}",
        source.asked()
    );
    (sandbox, source, lock)
}

/// The install, then the patched parts: what they answer is what CRuby's
/// answer, and concurrent-ruby's own specs of them pass.
#[test]
fn concurrent_ruby_rosicler_installs_in_concurrent_rubys_place_and_answers_as_crubys() {
    let (sandbox, _source, lock) = installed("specs");

    // Bundler.setup activates the concurrent-ruby the lock names, `require`
    // loads concurrent-ruby-rosicler's files, and none of them warns that it
    // does not know the engine.
    let out = sandbox
        .rosicler()
        .args([
            "run",
            "-w",
            "-e",
            r#"require "bundler/setup"
require "concurrent"
puts Gem.loaded_specs["concurrent-ruby"].full_name
p Concurrent::VERSION, Concurrent.on_rosicler?
map = Concurrent::Map.new { |m, key| m.compute_if_absent(key) { [] } }
p map[:subscribers]"#,
        ])
        .output()
        .unwrap();
    assert_eq!(String::from_utf8_lossy(&out.stderr), "");
    assert_eq!(
        ok(&out, "rosicler run -e"),
        "concurrent-ruby-1.3.8\n\"1.3.8\"\ntrue\n[]\n"
    );

    // The patched parts as CRuby's concurrent-ruby 1.3.8 answers.
    sandbox.write(
        "surface.rb",
        &fs::read_to_string(fixture().join("surface.rb")).unwrap(),
    );
    let out = sandbox
        .rosicler()
        .args(["run", "surface.rb"])
        .output()
        .unwrap();
    let printed = ok(&out, "rosicler run surface.rb");
    let expected = fs::read_to_string(fixture().join("surface.txt")).unwrap();
    for (line, (got, want)) in printed.lines().zip(expected.lines()).enumerate() {
        assert_eq!(
            got,
            want,
            "surface.rb line {} differs from CRuby's",
            line + 1
        );
    }
    assert_eq!(
        printed.lines().count(),
        expected.lines().count(),
        "{printed}"
    );
    assert_eq!(String::from_utf8_lossy(&out.stderr), "");

    // concurrent-ruby's specs of them, under the RSpec the lock names, as its
    // `.rspec` runs them, but four examples, for what is Rosicler's and not
    // the gem's. "works in a Ractor" returns a Proc from a Ractor, which
    // Rosicler does not do yet. The others pass but take minutes: the two of
    // "collision resistance", a Hash whose keys share one hash being slow, and
    // Set's "#each", which deletes 38,000 times from a Set, each a copy of it
    // (`Hash#delete`). `surface.rb` checks that `each` holds the set.
    let out = sandbox
        .rosicler()
        .args([
            "run",
            "-e",
            r#"require "bundler/setup"
require "rspec/core"
RSpec.configure do |config|
  config.filter_run_excluding(full_description: /collision resistance|works in a Ractor|Concurrent::Set concurrency #each/)
end
load Gem.bin_path("rspec-core", "rspec")"#,
            "--",
            "--require",
            "spec_helper",
            "--no-color",
            "--format",
            "documentation",
            "spec",
        ])
        .output()
        .unwrap();
    let printed = String::from_utf8_lossy(&out.stdout).into_owned();
    let report = format!(
        "{printed}\nstderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(
        out.status.success(),
        "concurrent-ruby's specs failed\n{report}"
    );
    // The one pending marks itself so for the synchronized map, on any engine.
    assert!(
        printed.contains("\n103 examples, 0 failures, 1 pending\n"),
        "{report}"
    );
    assert!(
        printed.contains("updates dont block reads (PENDING: "),
        "{report}"
    );
    assert_eq!(sandbox.read("Gemfile.lock"), lock);
}

/// Stock RubyGems and Bundler against the source that lists
/// concurrent-ruby-rosicler: CRuby 4.0's `gem` and `bundle`, which
/// `ROSICLER_CRUBY_BUNDLER` says are on `PATH`, resolve `concurrent-ruby` by
/// name and never ask for `concurrent-ruby-rosicler`. `bundle lock --update`
/// resolves the project afresh to the same lockfile; `bundle install` installs
/// upstream's own gem, which the source carries too; `gem install
/// concurrent-ruby` goes for its specification, which the source does not, so
/// it stops there.
#[test]
fn stock_rubygems_and_bundler_never_pick_the_rosicler_gem() {
    if std::env::var_os("ROSICLER_CRUBY_BUNDLER").is_none() {
        eprintln!(
            "skipped: set ROSICLER_CRUBY_BUNDLER, with CRuby 4.0's gem and bundle on PATH, to run \
             stock RubyGems and Bundler against the source with concurrent-ruby-rosicler"
        );
        return;
    }
    let (sandbox, source, lock) = installed("stock");

    // What each stock command asks the source, from when it starts.
    let asked_by = |command: &mut Command| {
        let from = source.asked().len();
        let out = command.output().expect("CRuby's tools run");
        (out, source.asked()[from..].to_vec())
    };
    let bundle = |args: &[&str]| {
        let mut command = sandbox.command("bundle");
        command
            .args(args)
            .env("BUNDLE_GEMFILE", sandbox.project().join("Gemfile"))
            .env("BUNDLE_APP_CONFIG", sandbox.root.join("bundle-config"))
            .env("BUNDLE_PATH", sandbox.root.join("bundle-path"))
            .env("BUNDLE_USER_HOME", sandbox.root.join("bundle-user-home"));
        command
    };

    let (out, asked) = asked_by(&mut bundle(&["lock", "--update"]));
    ok(&out, "bundle lock --update");
    assert_eq!(
        sandbox.read("Gemfile.lock"),
        lock,
        "bundle lock --update changed the lockfile"
    );
    assert!(
        asked.iter().any(|p| p == "/info/concurrent-ruby"),
        "{asked:?}"
    );
    assert!(!asked.iter().any(|p| p.contains("rosicler")), "{asked:?}");

    let (out, asked) = asked_by(&mut bundle(&["install"]));
    ok(&out, "bundle install");
    assert!(
        asked.iter().any(|p| p == "/gems/concurrent-ruby-1.3.8.gem"),
        "{asked:?}"
    );
    assert!(!asked.iter().any(|p| p.contains("rosicler")), "{asked:?}");
    assert_eq!(
        sandbox.read("Gemfile.lock"),
        lock,
        "bundle install changed the lockfile"
    );

    let mut gem_install = sandbox.command("gem");
    gem_install
        .args([
            "install",
            "concurrent-ruby",
            "--version",
            "1.3.8",
            "--clear-sources",
            "--no-document",
        ])
        .arg("--source")
        .arg(format!("{}/", source.url))
        .arg("--install-dir")
        .arg(sandbox.root.join("gem-install"))
        .env("HOME", sandbox.root.join("gem-home"));
    let (out, asked) = asked_by(&mut gem_install);
    assert!(!out.status.success(), "{out:?}");
    assert!(
        asked.iter().any(|p| p == "/info/concurrent-ruby"),
        "{asked:?}"
    );
    assert!(
        asked
            .iter()
            .any(|p| p.starts_with("/quick/Marshal.4.8/concurrent-ruby-1.3.8")),
        "{asked:?}"
    );
    assert!(!asked.iter().any(|p| p.contains("rosicler")), "{asked:?}");
}
