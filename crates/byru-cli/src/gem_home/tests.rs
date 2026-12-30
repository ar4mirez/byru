use std::path::Path;

use super::*;

fn fixture(name: &str) -> String {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/gem_home")
        .join(name);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

#[test]
fn bin_stubs_are_the_ones_rubygems_writes() {
    assert_eq!(
        app_script_text("byru", "alpha", "alpha"),
        fixture("bin/alpha")
    );
    // Bundler's own stub sets BUNDLER_VERSION and skips `Gem.use_gemdeps`;
    // the executable's name is escaped for its single quotes.
    assert_eq!(
        app_script_text("byru", "bundler", "it's\\x"),
        fixture("bundler-stub")
    );
}

/// A store entry for `name` `version` whose gem ships `exe/shared`.
fn entry(store_gems: &Path, name: &str, version: &str) -> (GemId, std::path::PathBuf) {
    let entry = store_gems.join(format!("{name}-{version}"));
    std::fs::create_dir_all(entry.join("gem/exe")).unwrap();
    std::fs::write(entry.join("gem/exe/shared"), "puts 1\n").unwrap();
    std::fs::write(
        entry.join("metadata"),
        format!(
            "--- !ruby/object:Gem::Specification\nname: {name}\nversion: !ruby/object:Gem::Version\n  \
             version: {version}\nsummary: s\nspecification_version: 4\nbindir: exe\n\
             executables:\n- shared\n"
        ),
    )
    .unwrap();
    (GemId::new(name, version, "ruby").unwrap(), entry)
}

#[test]
fn an_executable_two_gems_share_is_written_once_for_the_later() {
    let dir = std::env::temp_dir().join(format!("byru-gem-home-unit-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let store_gems = dir.join("store/gems");
    let home = dir.join("home");
    let gems = [
        entry(&store_gems, "one", "1.0"),
        entry(&store_gems, "two", "1.0"),
    ];
    let first = link(&home, &gems).unwrap();
    assert_eq!(
        first.warnings,
        ["bin/shared: two-1.0 and one-1.0 both have it; two-1.0 wins"]
    );
    assert_eq!(
        std::fs::read_to_string(home.join("bin/shared")).unwrap(),
        app_script_text("byru", "two", "shared")
    );
    let again = link(&home, &gems).unwrap();
    let outcomes: Vec<String> = again
        .linked
        .iter()
        .map(|(gem, outcome)| format!("{gem}: {outcome}"))
        .collect();
    assert_eq!(outcomes, ["one-1.0: current", "two-1.0: current"]);
    assert_eq!(
        std::fs::read_to_string(home.join("bin/shared")).unwrap(),
        app_script_text("byru", "two", "shared")
    );
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_scope_view_links_each_subdirectory_and_keeps_what_is_not_byrus() {
    let dir = std::env::temp_dir().join(format!("byru-gem-home-scope-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let home = dir.join("gem_home");
    let store_gems = dir.join("store/gems");
    link(&home, &[entry(&store_gems, "one", "1.0")]).unwrap();
    // CRuby's Bundler, having installed into the scope itself, left a real
    // directory where one link would go.
    std::fs::create_dir_all(home.join("ruby/4.0.0/doc")).unwrap();
    // `bin` as a link to the home's own, which is replaced by a directory.
    std::os::unix::fs::symlink("../../bin", home.join("ruby/4.0.0/bin")).unwrap();
    let warnings = scope_view(&home, "ruby/4.0.0").unwrap();
    assert_eq!(
        warnings,
        [format!(
            "{}: already there, and not Byru's; Bundler reading ruby/4.0.0 will not see the gems Byru installs",
            home.join("ruby/4.0.0/doc").display()
        )]
    );
    for sub in SUBDIRECTORIES {
        let link = home.join("ruby/4.0.0").join(sub);
        if sub == "doc" || sub == "bin" {
            assert!(!link.is_symlink());
            continue;
        }
        assert_eq!(
            std::fs::read_link(&link).unwrap(),
            Path::new("../..").join(sub)
        );
    }
    // And `bundler/`, where Bundler looks for git checkouts.
    assert_eq!(
        std::fs::read_link(home.join("ruby/4.0.0/bundler")).unwrap(),
        Path::new("../../bundler")
    );
    assert_eq!(
        std::fs::read_to_string(home.join("ruby/4.0.0/specifications/one-1.0.gemspec")).unwrap(),
        std::fs::read_to_string(home.join("specifications/one-1.0.gemspec")).unwrap()
    );
    // CRuby's view has CRuby's stubs; Byru's view, Byru's.
    assert_eq!(
        std::fs::read_to_string(home.join("ruby/4.0.0/bin/shared")).unwrap(),
        app_script_text("ruby", "one", "shared")
    );
    scope_view(&home, "byru/4.0.0").unwrap();
    assert_eq!(
        std::fs::read_link(home.join("byru/4.0.0/bin")).unwrap(),
        Path::new("../../bin")
    );
    // A stub of CRuby's own is kept; one for a gem no longer there goes.
    std::fs::write(home.join("ruby/4.0.0/bin/theirs"), "#!/bin/sh\n").unwrap();
    // As is the stub CRuby's `bundle install` wrote for a gem it installed
    // into the shared GEM_HOME and Byru did not link.
    std::fs::write(home.join("specifications/foo-2.0.gemspec"), "").unwrap();
    std::fs::write(
        home.join("ruby/4.0.0/bin/foo"),
        app_script_text("ruby", "foo", "foo"),
    )
    .unwrap();
    link(&home, &[]).unwrap();
    scope_view(&home, "ruby/4.0.0").unwrap();
    assert!(!home.join("ruby/4.0.0/bin/shared").exists());
    assert!(home.join("ruby/4.0.0/bin/theirs").exists());
    assert!(home.join("ruby/4.0.0/bin/foo").exists());
    // A symlink leading elsewhere is put right; one already right stays.
    std::fs::remove_file(home.join("ruby/4.0.0/gems")).unwrap();
    std::os::unix::fs::symlink("/nowhere", home.join("ruby/4.0.0/gems")).unwrap();
    scope_view(&home, "ruby/4.0.0").unwrap();
    assert_eq!(
        std::fs::read_link(home.join("ruby/4.0.0/gems")).unwrap(),
        Path::new("../../gems")
    );
    let _ = std::fs::remove_dir_all(&dir);
}

/// The path gem `gem-1.0`, read at `dir`.
fn path_gem(dir: &Path) -> LocalLink {
    std::fs::create_dir_all(dir).unwrap();
    std::fs::write(dir.join("mine.rb"), "MINE = 1\n").unwrap();
    LocalLink {
        full_name: "gem-1.0".to_owned(),
        name: "gem".to_owned(),
        gem_dir: dir.to_owned(),
        copied: false,
        gemspec: "# gem\n".to_owned(),
        require_paths: Vec::new(),
        bindir: None,
        executables: Vec::new(),
        extensions: Vec::new(),
    }
}

/// An install stops, its copies failing, after it recorded that a path gem's
/// symlink is to lead elsewhere and before it does.
#[test]
fn a_symlink_is_byrus_when_an_install_stopped_before_replacing_it() {
    let dir = std::env::temp_dir().join(format!("byru-gem-home-stopped-{}", std::process::id()));
    for recorded in [true, false] {
        for dropped in [false, true] {
            let _ = std::fs::remove_dir_all(&dir);
            let home = dir.join("home");
            let at = home.join("gems/gem-1.0");
            let (old, new) = (path_gem(&dir.join("old")), path_gem(&dir.join("new")));
            link_all(&home, &[], std::slice::from_ref(&old), &[]).unwrap();
            if !recorded {
                std::fs::remove_file(home.join(LINKS)).unwrap();
            }
            let missing = LocalLink {
                full_name: "missing-1.0".to_owned(),
                name: "missing".to_owned(),
                gem_dir: dir.join("missing"),
                copied: true,
                ..old.clone()
            };
            link_all(&home, &[], &[new.clone(), missing], &[]).unwrap_err();
            assert_eq!(std::fs::read_link(&at).unwrap(), old.gem_dir);

            if dropped {
                let report = link(&home, &[]).unwrap();
                assert_eq!(report.removed, ["gem-1.0"]);
                assert!(std::fs::symlink_metadata(&at).is_err());
                assert!(!home.join("specifications/gem-1.0.gemspec").exists());
            } else {
                link_all(&home, &[], std::slice::from_ref(&new), &[]).unwrap();
                assert_eq!(std::fs::read_link(&at).unwrap(), new.gem_dir);
            }
            for gem in [&old, &new] {
                assert!(gem.gem_dir.join("mine.rb").is_file());
            }

            // Done, so the old text is no longer one Byru wrote.
            let _ = std::fs::remove_file(&at);
            std::os::unix::fs::symlink(&old.gem_dir, &at).unwrap();
            let refused = link_all(&home, &[], std::slice::from_ref(&new), &[]);
            assert!(matches!(refused, Err(Error::Occupied(path)) if path == at));
        }
    }
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_checkouts_symlink_is_byrus_when_it_leads_into_a_store() {
    for (text, made) in [
        ("/h/.byru/store/git/repo-ab/checkout", true),
        ("/h/.byru/store/git/repo-ab-submodules/checkout", true),
        ("/src/repo", false),
        ("/srv/store/git/repo", false),
    ] {
        assert_eq!(into_git_store(Path::new(text)), made, "{text}");
    }
}
