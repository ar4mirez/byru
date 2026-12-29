# Renames the project, one phase at a time, so that a rename is a command to
# run again and compare rather than a diff to read.
#
#   ruby scripts/rename.rb crates   OLD NEW
#   ruby scripts/rename.rb identity OLD NEW --marker OLDBC=NEWBC...
#   ruby scripts/rename.rb docs     OLD NEW [--marker OLDBC=NEWBC...]
#   ruby scripts/rename.rb --self-test
#
# `crates` renames the crates' folders and names. `identity` renames the rest
# of what is not documentation: the command, the engine's name, variables,
# paths, gems, release files, fixtures. `docs` renames docs/, README.md and
# CLAUDE.md. Run them in that order; the tree builds after each.
#
# OLD and NEW are lowercase; `Old` and `OLD` follow from them. The markers in
# file formats do not, because each is exactly 8 bytes whatever the name's
# length: `--marker` gives each one's replacement, spelled as in the source
# (`ABCDEFG\0` is 8 bytes). Two things stop the run before anything is written:
# a marker that starts with OLD and was not given, and one that was given and is
# in none of the phase's files. A marker that does not start with OLD, because
# a long name was cut short, is seen only when it is given.
#
# It works on the repository the current directory is in, which must be clean,
# and needs `git` and `cargo fmt`. It stages what it did and prints the id of
# the resulting tree, the same for the same commit, arguments and rustfmt. It
# never commits and never uses the network. The end of its output is every
# place the old name is left.

require "open3"
require "stringio"
require "tmpdir"
require "zlib"

PHASES = %w[crates identity docs]
HISTORY = %r{\A(docs/prd/|CHANGELOG\.md\z)}
DOCS = %r{\A(docs/|README\.md\z|CLAUDE\.md\z)}
SELF = "scripts/rename.rb"

def refuse(why) = abort("rename.rb: #{why}")

def run(*command)
  out, status = Open3.capture2(*command)
  status.success? ? out : refuse("`#{command.join(" ")}` failed")
rescue Errno::ENOENT
  refuse "no `#{command.first}` on PATH"
end

# Every tracked path. A submodule is a directory and a link is not read.
def tracked = run("git", "ls-files", "-z").split("\0")
def readable(paths) = paths.select { |path| File.file?(path) && !File.symlink?(path) }
def binary?(bytes) = bytes.byteslice(0, 8000).include?("\0")

# The phase that renames what is in `path`, or nil for what stays.
def phase_of(path)
  return if path == SELF || path.match?(HISTORY)
  path.match?(DOCS) ? "docs" : "identity"
end

# What a compressed file holds: a `.gem` is a tar of gzip members.
def unpacked(bytes)
  out = +"".b
  at = -1
  while (at = bytes.index("\x1F\x8B\x08".b, at + 1))
    begin
      out << Zlib::GzipReader.new(StringIO.new(bytes.byteslice(at..))).read.b
    rescue Zlib::Error
      next # Three bytes that only look like a member's start.
    end
  end
  out
end

def rename(phase, old, new, markers)
  [old, new].each do |name|
    # `__NAME` and a NUL fit the 16 bytes a Mach-O segment's name has.
    refuse "#{name.inspect} is not 2 to 13 of a-z and 0-9" unless name.match?(/\A[a-z][a-z0-9]{1,12}\z/)
  end
  refuse "#{new.inspect} contains #{old.inspect}" if new.include?(old)
  markers.each do |pair|
    pair.each do |marker|
      size = marker.gsub("\\0", "0").bytesize
      refuse "marker #{marker} is #{size} bytes, not 8" unless size == 8
    end
  end
  refuse "two markers become the same" unless markers.values.uniq.size == markers.size
  Dir.chdir(run("git", "rev-parse", "--show-toplevel").chomp)
  refuse "the tree is not clean" unless run("git", "status", "--porcelain").empty?
  run("cargo", "fmt", "--version") # Before anything is written.

  # Not ours to rename: another project's gem, another project, a repository
  # with its own rename, and files that keep their names.
  kept = %r{bundler-#{old}|matz/#{old}|#{old}-demo|docs/prd/[\w.-]+}
  names = [old, old.capitalize, old.upcase].zip([new, new.capitalize, new.upcase]).to_h
  crates = Dir["crates/#{old}-*"].map { |dir| dir.delete_prefix("crates/#{old}-") }
  crate = /(?<![A-Za-z0-9])#{old}(?=[-_](?:#{crates.join("|")})(?![A-Za-z0-9_]))/
  marker = /(?<![A-Za-z0-9_])#{old.upcase}(?:[A-Z0-9]|\\0)+/
  pattern = phase == "crates" ? /#{kept}|#{crate}/ : /#{kept}|#{marker}|#{Regexp.union(markers.keys + names.keys)}/
  refuse "no crates/#{old}-*" if phase == "crates" && crates.empty?

  # Every edit is worked out before the first is written.
  into = names.merge(markers)
  used = []
  mine = ->(path) { phase_of(path) == (phase == "docs" ? "docs" : "identity") }
  replace = lambda do |text, where|
    text.gsub(pattern) do |found|
      refuse "#{where}: no --marker for #{found}" if found.match?(/\A#{marker}\z/) && !markers.key?(found)
      used << found if markers.key?(found)
      into.fetch(found, found)
    end
  end
  edits = readable(tracked.select(&mine)).filter_map do |path|
    text = File.binread(path)
    next if binary?(text)
    changed = replace.(text, path)
    [path, changed] if changed != text
  end
  unused = phase == "crates" ? [] : markers.keys - used
  refuse "no #{unused.join(" or ")} in the files of `#{phase}`" if unused.any?
  edits.each { |path, text| File.binwrite(path, text) }

  # A folder moves whole, with what Git ignores in it, then what is inside it.
  loop do
    moves = tracked.select(&mine).filter_map do |path|
      parts = path.split("/")
      depth = parts.index.with_index { |part, i| replace.(parts[0..i].join("/"), path) != parts[0..i].join("/") }
      parts[0..depth].join("/") if depth
    end
    break if moves.empty?
    moves.uniq.each { |from| run("git", "mv", from, replace.(from, from)) }
  end

  sort_lock if File.exist?("Cargo.lock")
  run("cargo", "fmt", "--all")
  run("git", "add", "--update")
  report(phase, old, kept)
  puts "", "#{edits.size} files edited. Tree #{run("git", "write-tree").chomp}"
end

# Cargo keeps packages, and each one's dependencies, in order of name.
def sort_lock
  by_name = ->(list) { list.sort_by.with_index { |item, i| [item[/"([^" ]+)/, 1], i] } }
  head, *packages = File.read("Cargo.lock").split(/^\[\[package\]\]\n/)
  packages.map! do |package|
    package.rstrip.gsub(/(?<=dependencies = \[\n).*?(?=^\])/m) { |list| by_name.(list.lines).join }
  end
  File.write("Cargo.lock", head + by_name.(packages).map { |package| "[[package]]\n#{package}\n" }.join("\n"))
end

# Every place the old name is left, in any case, in a file or its path.
def report(phase, old, kept)
  name = /#{old}/i
  keep = Hash.new(0)
  later = Hash.new(0)
  person = []
  done = PHASES.index(phase)
  tracked.each do |path|
    turn = phase_of(path)
    note = lambda do |text, where|
      left = text.gsub(kept, "").scan(name).size
      held = text.scan(name).size - left
      keep["#{where}: #{text.strip}"] += held if held > 0 && turn
      next if left == 0
      if turn.nil? then keep["#{path} (#{path == SELF ? "this script" : "history"})"] += left
      elsif PHASES.index(turn) > done then later[turn] += left
      else person << "#{where}: #{text.strip}"
      end
    end
    note.(path.b, path)
    next if readable([path]).empty?
    bytes = File.binread(path)
    if binary?(bytes) || bytes.start_with?("\x1F\x8B".b)
      next if turn && PHASES.index(turn) > done
      person << "#{path}: holds the name, build it again" if (bytes + unpacked(bytes)).match?(name)
    else
      bytes.each_line.with_index(1) { |line, n| note.(line, "#{path}:#{n}") }
    end
  end
  later.each { |turn, count| puts "Left for `#{turn}`: #{count}" }
  puts "", "Kept on purpose: #{keep.values.sum}"
  keep.each { |where, count| puts "  #{count}  #{where}" }
  puts "", "Needs a person: #{person.size}"
  person.each { |where| puts "  #{where}" }
end

# A made-up tree with one of each thing the phases must tell apart.
def self_test
  script = File.expand_path(__FILE__)
  # The last one is a marker cut from a longer name: it does not start with ACORN.
  markers = ["--marker", "ACORN001=WALNUT01", "--marker", "ACORNX\\0\\0=WALNUT\\0\\0", "--marker", "ACRNMAP1=WALNUTM1"]
  git = ["git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"]
  check = ->(what, ok) { ok ? puts("ok: #{what}") : abort("self-test: #{what}") }
  Dir.mktmpdir do |dir|
    Dir.chdir(dir)
    files = {
      "Cargo.toml" => "[workspace]\nmembers = [\"crates/*\"]\n",
      "Cargo.lock" => "version = 4\n\n[[package]]\nname = \"acorn-ast\"\nversion = \"0.1.0\"\n\n" \
                      "[[package]]\nname = \"oak\"\nversion = \"1.0.0\"\ndependencies = [\n \"acorn-ast\",\n \"pine\",\n]\n",
      "crates/acorn-ast/Cargo.toml" => "[package]\nname = \"acorn-ast\"\nedition = \"2024\"\n",
      "crates/acorn-ast/src/lib.rs" => "pub const TRAILER: &[u8; 8] = b\"ACORN001\";\n" \
                                       "pub const HEADER: &[u8; 8] = b\"ACORNX\\0\\0\";\n" \
                                       "pub const MAP: &[u8; 8] = b\"ACRNMAP1\";\n" \
                                       "pub const HOME: &str = \"ACORN_HOME\";\n",
      "lib/acorn/ffi.rb" => "# bundler-acorn, matz/acorn, docs/prd/1-acorn-ast.md\nAcorn = acorn_ast_init\n",
      "docs/prd/1-acorn-ast.md" => "acorn\n",
      "docs/format.md" => "acorn-ast writes `ACORN001`\n",
      "CHANGELOG.md" => "Acorn\n"
    }
    files.each do |path, text|
      run("mkdir", "-p", File.dirname(path))
      File.write(path, text)
    end
    commit = lambda do
      run("git", "add", "-A")
      run(*git, "commit", "-qm", "a tree")
    end
    run("git", "init", "-q")
    commit.()
    rename = ->(*args) { Open3.capture2e("ruby", script, *args) }
    refused = lambda do |what, says, *args|
      out, status = rename.(*args)
      check.(what, !status.success? && out.include?(says) && run("git", "diff", "HEAD").empty?)
    end

    refused.("a marker of 9 bytes", "9 bytes, not 8", "identity", "acorn", "walnut", "--marker", "ACORN001=WALNUT001")
    refused.("a marker not given", "no --marker for ACORNX", "identity", "acorn", "walnut", *markers.first(2))
    refused.("a marker that is nowhere", "no ACRNMAP2 in", "identity", "acorn", "walnut", *markers, "--marker", "ACRNMAP2=WALNUTM2")
    refused.("a name too long for a segment", "2 to 13", "crates", "acorn", "a" * 14)
    refused.("a name that contains the old one", "contains", "identity", "acorn", "acorns", *markers)
    File.write("untracked", "")
    refused.("a tree with changes", "not clean", "crates", "acorn", "walnut")
    File.delete("untracked")

    PHASES.each do |phase|
      trees = Array.new(2) do
        run("git", "reset", "-q", "--hard")
        out, status = rename.(phase, "acorn", "walnut", *(phase == "docs" ? markers.first(2) : markers))
        abort(out) unless status.success?
        out[/Tree (\h+)/, 1]
      end
      check.("`#{phase}` twice gives one tree", trees.uniq.size == 1)
      if phase == "crates"
        check.("`crates` leaves the rest", File.read("crates/walnut-ast/src/lib.rs") == files["crates/acorn-ast/src/lib.rs"])
        check.("Cargo.lock is in order", File.read("Cargo.lock") ==
          "version = 4\n\n[[package]]\nname = \"oak\"\nversion = \"1.0.0\"\ndependencies = [\n \"pine\",\n \"walnut-ast\",\n]\n\n" \
          "[[package]]\nname = \"walnut-ast\"\nversion = \"0.1.0\"\n")
      end
      commit.()
    end
    source = File.read("crates/walnut-ast/src/lib.rs")
    check.("the markers", source.include?('b"WALNUT01"') && source.include?('b"WALNUT\0\0"') &&
      source.include?('b"WALNUTM1"'))
    check.("a variable", source.include?('"WALNUT_HOME"'))
    check.("the kept names", File.read("lib/walnut/ffi.rb") ==
      "# bundler-acorn, matz/acorn, docs/prd/1-acorn-ast.md\nWalnut = walnut_ast_init\n")
    check.("the history", File.read("docs/prd/1-acorn-ast.md") + File.read("CHANGELOG.md") == "acorn\nAcorn\n")
    check.("the docs", File.read("docs/format.md") == "walnut-ast writes `WALNUT01`\n")
  ensure
    Dir.chdir("/")
  end
end

if ARGV == ["--self-test"]
  self_test
else
  phase, old, new, *rest = ARGV
  pairs = rest.each_slice(2).map { |flag, pair| flag == "--marker" && pair.to_s.split("=", 2) }
  unless PHASES.include?(phase) && new && pairs.all? { |pair| pair && pair.size == 2 }
    refuse "usage: rename.rb crates|identity|docs OLD NEW [--marker OLD=NEW]..."
  end
  rename(phase, old, new, pairs.to_h)
end
