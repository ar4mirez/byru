# Runs a group of Active Support's own test files (#130), unchanged, in one
# process, from a checkout's `activesupport/`, the current directory:
#
#   suite.rb GROUP     every file of the group, all of it
#
# `build.rb` runs it on CRuby, which is what `cruby/GROUP.txt` holds, and
# `tests/activesupport.rs` on Rosicler. The groups are every file there is: a
# file no group takes is an error.
#
# How each test ended goes to the file `ACTIVESUPPORT_SUITE_RESULTS` names, one
# `<mark> <Class>#<test>` line each: `.` passed, `S` skipped, `F` failed, `E`
# an error, and `L <file>` for a file that did not load. A failure's message
# follows on lines starting with a tab, for the reader of a run that differs.

GROUPS = {
  "core_ext" => %r{\Atest/core_ext/},
  "a-e" => %r{\Atest/(?!core_ext/)[a-e]},
  "f-m" => %r{\Atest/[f-m]},
  "n-z" => %r{\Atest/[n-z]}
}.freeze

files = Dir["test/**/*_test.rb"].sort
abort "suite.rb: no tests under #{Dir.pwd}/test" if files.empty?
strays = files.reject { |file| GROUPS.values.one? { |group| group.match?(file) } }
abort "suite.rb: in no group, or in two: #{strays.join(" ")}" unless strays.empty?
group = GROUPS.fetch(ARGV.first) { abort "suite.rb: a group, one of #{GROUPS.keys.join(" ")}" }
files = files.grep(group)
# The same order every time, for a failure to be found again.
ARGV.replace(["--seed", "1"])

require "minitest"

module ActiveSupportSuiteResults
  FILE = File.open(ENV.fetch("ACTIVESUPPORT_SUITE_RESULTS"), "w")
  FILE.sync = true

  # A test's name can hold an object's address, which no two runs agree on, or
  # the end of a line.
  def self.write(mark, name, message = nil)
    name = name.dup.force_encoding("UTF-8").scrub.gsub(/0x\h+/, "0x").gsub(/[\r\n]/) { |c| c.dump[1..-2] }
    text = "#{mark} #{name}\n"
    text << message.dup.force_encoding("UTF-8").scrub.gsub(/^/, "\t") << "\n" if message
    FILE.write(text)
  end

  class Reporter < Minitest::AbstractReporter
    def record(result)
      messages = result.failures.map(&:message).join("\n") unless result.passed? || result.skipped?
      ActiveSupportSuiteResults.write(result.result_code, "#{result.klass}##{result.name}", messages)
    end
  end

  def self.minitest_plugin_init(_options)
    Minitest.reporter << Reporter.new
  end
end
Minitest.extensions << ActiveSupportSuiteResults

files.each do |file|
  require File.expand_path(file)
rescue LoadError, StandardError => e
  ActiveSupportSuiteResults.write("L", file, e.message)
end
