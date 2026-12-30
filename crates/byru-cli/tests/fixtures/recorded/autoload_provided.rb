# What an autoload is while the file it names is loaded, loading or neither:
# every way to write the name against every way to load the file, and
# `$LOAD_PATH` changed in between with the same name under two entries.
require "tmpdir"
$stderr = $stdout
D = File.realpath(Dir.mktmpdir)
at_exit { FileUtils.rm_rf(D) }
def show(l)
  a = begin; yield.inspect; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end
  puts "#{l}: #{a.gsub(D, "DIR")}"
end
$n = 0
def file(dir, name, body = nil)
  Dir.mkdir("#{D}/#{dir}") unless Dir.exist?("#{D}/#{dir}")
  File.write("#{D}/#{dir}/#{name}", body || "$runs << File.basename(__dir__)\nmodule M; class #{name.split(".").first.capitalize}; end; end\n")
end
def fresh; Object.send(:remove_const, :M) if defined?(M); Object.const_set(:M, Module.new { def self.const_added(n) = ($added << n; super) }); $runs = []; $added = []; end
def st(c) = [M.autoload?(c), M.const_defined?(c), M.constants.include?(c), M.const_source_location(c)&.size, $added.dup, $runs.dup]
$: .unshift("#{D}/a", "#{D}/b")
%w[a b].each { |d| Dir.mkdir("#{D}/#{d}") }
# [how registered, how loaded]
i = 0
forms = {"name" => ->(n) { n }, "name.rb" => ->(n) { n + ".rb" }, "abs" => ->(n) { "#{D}/b/#{n}" }, "abs.rb" => ->(n) { "#{D}/b/#{n}.rb" }, "./" => ->(n) { "./#{n}" }, "a/../b" => ->(n) { "#{D}/a/../b/#{n}" }, ".so" => ->(n) { n + ".so" }, "none" => ->(n) { "zz" + n }, "part" => ->(n) { "b/#{n}" }}
Dir.chdir("#{D}/b")
forms.each do |fl, f|
  %w[name abs ./].each do |gl|
    g = forms[gl]
    n = "k#{i += 1}"; c = n.capitalize.to_sym; file("b", "#{n}.rb"); fresh
    require g[n]; $added.clear
    M.send(:remove_const, c)
    show("loaded by #{gl}, autoload #{fl}") { M.autoload(c, f[n]); st(c) }
    show("  ref") { M.const_get(c).name }
    n = "k#{i += 1}"; c = n.capitalize.to_sym; fresh
    file("b", "#{n}.rb", "$runs << 1; $in = [st(#{c.inspect}), (M.const_get(#{c.inspect}) rescue $!.class)]\nmodule M; class #{c}; end; end\n$in << st(#{c.inspect})\n")
    M.autoload(c, f[n]); $in = nil
    show("autoload #{fl}, require #{gl}") { [require(g[n]), $in, st(c)] }
    n = "k#{i += 1}"; c = n.capitalize.to_sym; fresh; $c = c; $f = f[n]
    file("b", "#{n}.rb", "$runs << 1; M.autoload($c, $f); $in = [st($c), (M.const_get($c) rescue $!.class)]\nmodule M; class #{c}; end; end\n$in << st($c)\n"); $in = nil
    show("autoload #{fl} while loading by #{gl}") { [require(g[n]), $in, st(c)] }
    n = "k#{i += 1}"; c = n.capitalize.to_sym; fresh
    file("b", "#{n}.rb", "$runs << 1")
    M.autoload(c, f[n])
    show("autoload #{fl}, require #{gl}, defines nothing") { [require(g[n]), st(c), (M.const_get(c) rescue $!.class), st(c)] }
    n = "k#{i += 1}"; c = n.capitalize.to_sym; fresh
    file("b", "#{n}.rb", "$runs << 1; module M; class #{c}; end; end; raise 'x' if $runs.size == 1")
    M.autoload(c, f[n])
    show("autoload #{fl}, require #{gl}, raises") { [(require(g[n]) rescue $!.message), st(c), (M.const_get(c) rescue $!.class), st(c)] }
  end
end
puts "-- load path"
[["name", ->(n){n}], ["name.rb", ->(n){n+".rb"}]].each do |fl, f|
  { "prepend other" => [->{ $:.unshift("#{D}/a") }, %w[a b]], "drop first" => [->{ $:.delete("#{D}/a") }, %w[a b]],
    "file appears" => [nil, %w[b]], "both" => [->{}, %w[a b]], "drop all" => [->{ $:.delete("#{D}/a"); $:.delete("#{D}/b") }, %w[b]], "add only" => [->{ $:.unshift("#{D}/b") }, %w[b]] }.each do |k, (change, dirs)|
    %w[ref require_name require_abs_a require_abs_b].each do |how|
      n = "k#{i += 1}"; c = n.capitalize.to_sym; fresh
      $:.delete("#{D}/a"); $:.delete("#{D}/b")
      $:.unshift(*case k when "prepend other" then ["#{D}/b"] when "add only" then [] else ["#{D}/a", "#{D}/b"] end)
      $in = nil
      body = ->(d) { "$runs << #{d.inspect}; $in = st(#{c.inspect})\nmodule M; class #{c}; end; end\n" }
      dirs.each { |d| file(d, "#{n}.rb", body[d]) }
      M.autoload(c, f[n])
      change ? change.call : file("a", "#{n}.rb", body["a"])
      show("#{fl}, #{k}, #{how}") do
        r = case how when "ref" then M.const_get(c).name when "require_name" then require(n) when "require_abs_a" then require("#{D}/a/#{n}") else require("#{D}/b/#{n}") end
        [r, $in, st(c), (M.const_get(c).name rescue $!.class), st(c)]
      end
      show("   ") { [st(c), (M.const_get(c).name rescue $!.class), st(c)] }
    end
    # loaded one, then autoload
    dirs.each do |d|
      n = "k#{i += 1}"; c = n.capitalize.to_sym; fresh
      $:.delete("#{D}/a"); $:.delete("#{D}/b"); $:.unshift("#{D}/a", "#{D}/b")
      %w[a b].each { |x| file(x, "#{n}.rb") }
      require "#{D}/#{d}/#{n}"; M.send(:remove_const, c)
      show("#{fl}, loaded #{d} of a, b, then autoload") { M.autoload(c, f[n]); [st(c), (M.const_get(c).name rescue $!.class), st(c)] }
      if k == "drop first"
        $:.delete("#{D}/#{d}")
        show("  and its entry gone") { [st(c), (M.const_get(c).name rescue $!.class), st(c)] }
        $".delete("#{D}/#{d}/#{n}.rb")
        show("  and the feature gone") { [st(c), (M.const_get(c).name rescue $!.class), st(c)] }
      end
    end
  end
end
