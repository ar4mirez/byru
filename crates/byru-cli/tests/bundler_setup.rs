//! Bundler running on Byru, and plain Bundler beside it (#71, docs/cli.md,
//! "Bundler running on Byru"): `fixtures/bundler-setup` installed by
//! `byru install --frozen` from its lockfile, against rubygems.org's own `.gem`s
//! served on 127.0.0.1 (`fixtures/install/`, as `tests/install.rs` serves
//! them), then its `app.rb` booted through `require "bundler/setup"` under
//! `byru run`, with exactly the locked gems on the load path. Opt-in, with
//! `BYRU_CRUBY_BUNDLER` set and CRuby 4.0's `bundle` on `PATH`, CRuby's own
//! `bundle check` and `bundle exec ruby app.rb` in the same project, which
//! must find the same gems through the `.bundle/config` `byru install`
//! wrote. And `fixtures/plain` (rake) installed, whose executable each
//! engine's `bundle exec rake` runs on that engine. And `fixtures/bundler-platforms`
//! (#72), whose `platforms` gems Byru installs and Bundler on Byru loads
//! alike. Nothing touches the network beyond 127.0.0.1.

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const BYRU: &str = env!("CARGO_BIN_EXE_byru");
const RUBYGEMS: &str = "https://rubygems.org";

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
}

/// rubygems.org as `fixtures/install/` has it: `/versions` and
/// `/info/<gem>` from its `index/`, `/gems/<file>` from its `gems/`.
fn serve_rubygems() -> String {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let url = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            std::thread::spawn(move || serve(stream));
        }
    });
    url
}

fn serve(stream: TcpStream) {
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
    let root = fixtures().join("install");
    let file = path
        .strip_prefix('/')
        .filter(|p| !p.split('/').any(|part| part == ".." || part.is_empty()))
        .and_then(|p| match p.strip_prefix("gems/") {
            Some(gem) => fs::read(root.join("gems").join(gem)).ok(),
            None => fs::read(root.join("index").join(p)).ok(),
        });
    let (status, body) = match file {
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

/// `fixtures/<fixture>` copied into a project of its own, rubygems.org
/// replaced by the local server, with a Byru home of its own.
struct Sandbox {
    root: PathBuf,
}

impl Sandbox {
    fn new(fixture: &str, name: &str) -> Sandbox {
        let root = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .join("bundler-setup")
            .join(name);
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("project")).unwrap();
        let server = serve_rubygems();
        for entry in fs::read_dir(fixtures().join(fixture)).unwrap().flatten() {
            let text = fs::read_to_string(entry.path()).unwrap();
            fs::write(
                root.join("project").join(entry.file_name()),
                text.replace(RUBYGEMS, &server),
            )
            .unwrap();
        }
        Sandbox { root }
    }

    fn project(&self) -> PathBuf {
        self.root.join("project")
    }

    fn read(&self, name: &str) -> String {
        fs::read_to_string(self.project().join(name)).unwrap()
    }

    /// `program`, run in the project with nothing of the environment's
    /// gems, Ruby options or Bundler settings.
    fn command(&self, program: &str) -> Command {
        let mut command = Command::new(program);
        command
            .current_dir(self.project())
            .env("BYRU_HOME", self.root.join("home"));
        for (var, _) in std::env::vars_os() {
            let name = var.to_string_lossy();
            if name.starts_with("BUNDLE_")
                || name.starts_with("BUNDLER_")
                || name.starts_with("GEM_")
                || name.to_ascii_lowercase().ends_with("_proxy")
                || ["RUBYOPT", "RUBYLIB"].contains(&name.as_ref())
            {
                command.env_remove(&var);
            }
        }
        command
    }

    fn byru(&self, args: &[&str]) -> Output {
        self.command(BYRU).args(args).output().expect("byru runs")
    }

    /// CRuby's `bundle`, which `BYRU_CRUBY_BUNDLER` says is on `PATH`,
    /// with its own settings kept out of the user's home.
    fn cruby_bundle(&self, args: &[&str]) -> Output {
        self.command("bundle")
            .args(args)
            .env("BUNDLE_USER_HOME", self.root.join("bundle-user-home"))
            .output()
            .expect("CRuby's bundle runs")
    }

    /// `byru install --frozen`, expecting it to install the lockfile as
    /// it is. Frozen, so the lockfile is the fixture's on any platform: one
    /// whose platform it does not list would otherwise add it.
    fn install(&self) {
        self.install_frozen("+ base64 0.3.0\n+ rack 3.2.8\n+ rack-session 2.1.2\n");
    }

    /// `byru install --frozen`, expecting it to install `installed` and
    /// keep the lockfile as it is.
    fn install_frozen(&self, installed: &str) {
        let lock = self.read("Gemfile.lock");
        let out = self.byru(&["install", "--frozen"]);
        assert_eq!(ok(&out, "byru install --frozen"), installed);
        assert_eq!(self.read("Gemfile.lock"), lock, "the lockfile is kept");
    }
}

impl Drop for Sandbox {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

/// Its standard output, after checking it exited 0.
fn ok(out: &Output, what: &str) -> String {
    let stdout = String::from_utf8_lossy(&out.stdout).into_owned();
    assert!(
        out.status.success(),
        "{what} failed ({:?})\nstdout: {stdout}\nstderr: {}",
        out.status,
        String::from_utf8_lossy(&out.stderr)
    );
    stdout
}

/// What `app.rb` prints, booted by a Bundler running on `engine`: the same
/// gems either way, read in the GEM_HOME itself on Byru, whose Bundler knows
/// one (`scripts/vendor-stdlib.sh`), and through its view on CRuby.
fn app_output(engine: &str) -> String {
    let path = match engine {
        "byru" => ".byru/gem_home".to_owned(),
        _ => format!(".byru/gem_home/{engine}/4.0.0"),
    };
    format!(
        "visit 1\nvisit 2\nrack 3.2.8, rack-session 2.1.2\n\
         base64-0.3.0 rack-3.2.8 rack-session-2.1.2\n\
         base64 bundler rack rack-session\n\
         {path}\n"
    )
}

#[test]
fn bundler_setup_boots_the_app_byru_install_installed() {
    let sandbox = Sandbox::new("bundler-setup", "byru");
    sandbox.install();
    // `bundle config set --local path .byru/gem_home`'s file.
    assert_eq!(
        sandbox.read(".bundle/config"),
        "---\nBUNDLE_PATH: \".byru/gem_home\"\n"
    );
    // Where each engine's Bundler reads that path, though Byru's own
    // reads the GEM_HOME itself: the same directories,
    // but for CRuby's `bin/` (`gem_executables_run_on_byru_...`).
    let gem_home = sandbox.project().join(".byru/gem_home");
    for engine in ["ruby", "byru"] {
        let scope = gem_home.join(engine).join("4.0.0");
        for sub in ["gems", "specifications", "bin", "extensions"] {
            if engine == "ruby" && sub == "bin" {
                assert!(scope.join(sub).is_dir() && !scope.join(sub).is_symlink());
                continue;
            }
            assert_eq!(
                fs::read_link(scope.join(sub)).unwrap(),
                Path::new("../..").join(sub),
                "{engine}/4.0.0/{sub}"
            );
        }
    }
    let out = sandbox.byru(&["run", "app.rb"]);
    assert_eq!(ok(&out, "byru run app.rb"), app_output("byru"));
    // A second install has nothing to do.
    assert_eq!(
        ok(&sandbox.byru(&["install", "--frozen"]), "byru install"),
        "Nothing to change\n"
    );
}

/// CRuby's `bundle`, which `BYRU_CRUBY_BUNDLER` says is on `PATH`, for
/// CRuby 4.0: its `RbConfig::CONFIG["ruby_version"]` is the `4.0.0` the
/// views are made for.
#[test]
fn plain_bundle_exec_resolves_the_same_gems() {
    if std::env::var_os("BYRU_CRUBY_BUNDLER").is_none() {
        eprintln!("skipped: set BYRU_CRUBY_BUNDLER to run CRuby's bundle against the project");
        return;
    }
    let sandbox = Sandbox::new("bundler-setup", "cruby");
    sandbox.install();
    let check = sandbox.cruby_bundle(&["check"]);
    assert_eq!(
        ok(&check, "bundle check"),
        "The Gemfile's dependencies are satisfied\n"
    );
    let exec = sandbox.cruby_bundle(&["exec", "ruby", "app.rb"]);
    assert_eq!(ok(&exec, "bundle exec ruby app.rb"), app_output("ruby"));
}

/// A project whose lock names json 3, which Byru ships and CRuby's own json
/// is not: each runs its own from the one GEM_HOME.
#[test]
fn a_json_3_lock_runs_on_byru_and_on_cruby() {
    let sandbox = Sandbox::new("builtin-gem", "json-3");
    let lock = sandbox
        .read("Gemfile.lock")
        .replace("json (2.18.0)", "json (3.3.2)");
    fs::write(sandbox.project().join("Gemfile.lock"), lock).unwrap();
    sandbox.install_frozen("+ json 3.3.2\n+ stringio 3.2.0\n");
    let script = r#"require "bundler/setup"; require "json"
puts Gem.loaded_specs["json"].version, JSON.parse(JSON.generate({"a" => [1, 2.5, nil]})) == {"a" => [1, 2.5, nil]}
puts JSON::VERSION if RUBY_ENGINE == "byru""#;
    let byru = sandbox.byru(&["run", "-e", script]);
    assert_eq!(ok(&byru, "byru run -e"), "3.3.2\ntrue\n3.3.2\n");
    if std::env::var_os("BYRU_CRUBY_BUNDLER").is_none() {
        eprintln!("skipped: set BYRU_CRUBY_BUNDLER to run CRuby's bundle against the project");
        return;
    }
    let exec = sandbox.cruby_bundle(&["exec", "ruby", "-e", script]);
    assert_eq!(ok(&exec, "bundle exec ruby -e"), "3.3.2\ntrue\n");
}

/// `fixtures/plain` installed: rake, which has an executable.
fn install_rake(name: &str) -> Sandbox {
    let sandbox = Sandbox::new("plain", name);
    let out = sandbox.byru(&["install"]);
    assert_eq!(ok(&out, "byru install"), "+ rake 13.4.2\n");
    sandbox
}

/// Bundler running on Byru execs rake's stub from `byru/4.0.0/bin`,
/// the GEM_HOME's own, which runs it on Byru.
#[test]
fn gem_executables_run_on_byru_under_bundler_on_byru() {
    let sandbox = install_rake("rake-byru");
    let out = sandbox.byru(&[
        "run",
        "-e",
        "require 'bundler'; print Bundler::SharedHelpers.bundle_bin_path",
    ]);
    let bundle = ok(&out, "bundle_bin_path");
    let byru_dir = Path::new(BYRU).parent().unwrap();
    let path = std::env::var_os("PATH").unwrap_or_default();
    let path = std::env::join_paths(
        std::iter::once(byru_dir.to_owned()).chain(std::env::split_paths(&path)),
    )
    .unwrap();
    let exec = |args: &[&str]| {
        let out = sandbox
            .command(BYRU)
            .env("PATH", &path)
            .args(["run", &bundle, "exec"])
            .args(args)
            .output()
            .expect("byru runs");
        ok(&out, &format!("bundle exec {}", args.join(" ")))
    };
    assert_eq!(
        exec(&["rake", "-e", "puts RUBY_ENGINE, Rake::VERSION"]),
        "byru\n13.4.2\n"
    );
}

/// CRuby's plain `bundle exec` execs rake's stub from `ruby/4.0.0/bin`,
/// the one CRuby's RubyGems writes, which runs it on CRuby.
#[test]
fn plain_bundle_exec_runs_gem_executables_on_cruby() {
    if std::env::var_os("BYRU_CRUBY_BUNDLER").is_none() {
        eprintln!("skipped: set BYRU_CRUBY_BUNDLER to run CRuby's bundle against the project");
        return;
    }
    let sandbox = install_rake("rake-cruby");
    let exec = |args: &[&str]| {
        let out = sandbox.cruby_bundle(&[&["exec"], args].concat());
        ok(&out, &format!("bundle exec {}", args.join(" ")))
    };
    assert_eq!(exec(&["rake", "--version"]), "rake, version 13.4.2\n");
    assert_eq!(exec(&["rake", "-e", "puts RUBY_ENGINE"]), "ruby\n");
    // Byte for byte the stub `gem install` writes on CRuby, with the
    // `--env-shebang` Bundler installs with.
    let install_dir = sandbox.root.join("gem-install");
    let out = sandbox
        .command("gem")
        .args([
            "install",
            "--local",
            "--env-shebang",
            "--no-document",
            "--install-dir",
        ])
        .arg(&install_dir)
        .arg(fixtures().join("install/gems/rake-13.4.2.gem"))
        .output()
        .expect("CRuby's gem runs");
    ok(&out, "gem install rake");
    assert_eq!(
        sandbox.read(".byru/gem_home/ruby/4.0.0/bin/rake"),
        fs::read_to_string(install_dir.join("bin/rake")).unwrap()
    );
}

/// `fixtures/bundler-platforms` (#72): a gem in `platforms :ruby`, one for
/// `ruby_40`, the Ruby Byru is, one for `ruby_33`, one for `mri` and one
/// for `jruby`. `byru install` installs the first two and not the rest,
/// and stock Bundler running on Byru loads exactly those two: its
/// `CurrentRuby#ruby?` is true on any engine whose generic local platform
/// is `ruby` (every platform but Java and Windows), and `mri?` only on
/// RUBY_ENGINE "ruby". Nothing is skipped that Byru installed, so
/// `bundler/setup` has nothing to say.
#[test]
fn bundler_setup_loads_the_platforms_ruby_gems_byru_installed() {
    let sandbox = Sandbox::new("bundler-platforms", "platforms");
    sandbox.install_frozen("+ base64 0.3.0\n+ rack 3.2.8\n+ tilt 2.9.0\n");
    let gems = sandbox.project().join(".byru/gem_home/gems");
    let mut installed: Vec<String> = fs::read_dir(&gems)
        .unwrap()
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    installed.sort();
    assert_eq!(installed, ["base64-0.3.0", "rack-3.2.8", "tilt-2.9.0"]);

    let out = sandbox.byru(&["run", "app.rb"]);
    assert_eq!(
        ok(&out, "byru run app.rb"),
        "byru true false\nbase64-0.3.0 rack-3.2.8 tilt-2.9.0\n"
    );
    assert_eq!(String::from_utf8_lossy(&out.stderr), "");
}

/// Where a gem's files say they are: `__FILE__`, `__dir__`, `caller`, a
/// backtrace, a `require_relative`, `$LOADED_FEATURES`, beside what RubyGems
/// and Bundler say, each path written from the gem's `full_gem_path`.
const PATHS: &str = r##"
require "bundler/setup"
require "rack"
require "rack/builder"
require "rack/session/cookie"

SPEC = Gem.loaded_specs.fetch("rack")
SESSION = Gem.loaded_specs.fetch("rack-session")
def show(path) = path.sub(SPEC.full_gem_path, "RACK").sub(SESSION.full_gem_path, "SESSION")

puts Gem.path.any? { |dir| SPEC.full_gem_path == "#{dir}/gems/rack-3.2.8" }
puts SPEC.gem_dir == SPEC.full_gem_path, SPEC.loaded_from.start_with?(SPEC.base_dir)
puts Bundler.load.specs.find { |s| s.name == "rack" }.full_gem_path == SPEC.full_gem_path
puts File.realpath(SPEC.full_gem_path) == SPEC.full_gem_path
puts show(Rack::HERE[0]), show(Rack::HERE[1])
puts show(Rack::Builder.instance_method(:initialize).source_location[0])
Rack::Builder.new { puts show(caller_locations.find { |l| l.path.include?("/builder.rb") }.path) }
Rack::Builder.new { puts show(caller.grep(%r{/builder\.rb:})[0][/\A[^:]+/]) }
begin
  Rack::Builder.new { raise "here" }
rescue => e
  puts show(e.backtrace.grep(%r{/builder\.rb:})[0][/\A[^:]+/])
  puts show(e.backtrace_locations.find { |l| l.path.include?("/builder.rb") }.absolute_path)
end
puts $LOADED_FEATURES.grep(%r{/rack-session-[^/]+/}).map { |path| show(path) }.sort.first(2)
puts $LOADED_FEATURES.grep(%r{/gems/rack}).all? { |f| Gem.path.any? { |dir| f.start_with?("#{dir}/gems/") } }
"##;

const PATHS_OUTPUT: &str = "\
true
true
true
true
true
RACK/lib/rack/version.rb
RACK/lib/rack
RACK/lib/rack/builder.rb
RACK/lib/rack/builder.rb
RACK/lib/rack/builder.rb
RACK/lib/rack/builder.rb
RACK/lib/rack/builder.rb
SESSION/lib/rack/session/abstract/id.rb
SESSION/lib/rack/session/constants.rb
true
";

/// `PATHS` in the project, whose rack is in `gem_home`: a line added to it
/// says where it is, since rack asks for its own `__dir__` nowhere.
fn paths(sandbox: &Sandbox, gem_home: &Path, run: impl Fn(&[&str]) -> Output) -> String {
    let version = gem_home.join("gems/rack-3.2.8/lib/rack/version.rb");
    let text = fs::read_to_string(&version).unwrap();
    fs::write(
        &version,
        format!("{text}\nmodule Rack; HERE = [__FILE__, __dir__]; end\n"),
    )
    .unwrap();
    fs::write(sandbox.project().join("paths.rb"), PATHS).unwrap();
    ok(&run(&["paths.rb"]), "paths.rb")
}

#[test]
fn a_gems_files_are_where_rubygems_says_the_gem_is() {
    let sandbox = Sandbox::new("bundler-setup", "paths");
    sandbox.install();
    let gem_home = sandbox.project().join(".byru/gem_home");
    let out = paths(&sandbox, &gem_home, |args| {
        sandbox.byru(&[&["run"], args].concat())
    });
    assert_eq!(out, PATHS_OUTPUT);
    // Without Bundler, RubyGems reads the same directories.
    let script = r##"require "rack"; spec = Gem.loaded_specs["rack"]
puts Rack::HERE[0] == "#{spec.full_gem_path}/lib/rack/version.rb", spec.full_gem_path == "#{Gem.dir}/gems/rack-3.2.8""##;
    let out = sandbox.byru(&["run", "-e", script]);
    assert_eq!(ok(&out, "byru run -e"), "true\ntrue\n");
}

/// The same on CRuby, with the gems installed by its own RubyGems where its
/// Bundler looks for them: the output above is CRuby's.
#[test]
fn cruby_says_the_same_of_the_gems_rubygems_installs() {
    if std::env::var_os("BYRU_CRUBY_BUNDLER").is_none() {
        eprintln!("skipped: set BYRU_CRUBY_BUNDLER to run CRuby's bundle against the project");
        return;
    }
    let sandbox = Sandbox::new("bundler-setup", "paths-cruby");
    fs::create_dir_all(sandbox.project().join(".bundle")).unwrap();
    fs::write(
        sandbox.project().join(".bundle/config"),
        "---\nBUNDLE_PATH: \"vendor\"\n",
    )
    .unwrap();
    let gem_home = sandbox.project().join("vendor/ruby/4.0.0");
    let mut gem = sandbox.command("gem");
    gem.args(["install", "--local", "--ignore-dependencies"])
        .args(["--no-document", "--install-dir"])
        .arg(&gem_home);
    for name in ["base64-0.3.0", "rack-3.2.8", "rack-session-2.1.2"] {
        gem.arg(fixtures().join(format!("install/gems/{name}.gem")));
    }
    ok(&gem.output().expect("CRuby's gem runs"), "gem install");
    let out = paths(&sandbox, &gem_home, |args| {
        sandbox.cruby_bundle(&[&["exec", "ruby"], args].concat())
    });
    assert_eq!(out, PATHS_OUTPUT);
}

/// Active Support's `BacktraceCleaner` leaves out the frames of the gems
/// under `Gem.path`: its own tests of `clean_locations` pass with the gems
/// `byru install` installs, minitest's frames among those of each test.
#[test]
fn active_supports_backtrace_cleaner_knows_the_installed_gems() {
    let sandbox = Sandbox::new("backtrace-cleaner", "backtrace-cleaner");
    ok(&sandbox.byru(&["install", "--frozen"]), "byru install");

    let app = fixtures().join("activesupport/app/activesupport");
    let out = sandbox
        .command(BYRU)
        .env("PARALLEL_WORKERS", "1")
        .arg("run")
        .arg(format!("-I{}", app.join("lib").display()))
        .arg(format!("-I{}", app.join("test").display()))
        .arg(app.join("test/backtrace_cleaner_test.rb"))
        .args(["--name", "/BacktraceCleanerCleanLocationsTest/"])
        .output()
        .expect("byru runs");
    let stdout = ok(&out, "backtrace_cleaner_test.rb");
    assert!(
        stdout.contains("5 runs, ") && stdout.contains(" 0 failures, 0 errors, 0 skips"),
        "{stdout}"
    );
}
