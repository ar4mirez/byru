# Runs Zeitwerk's own test suite (#130) from a checkout, the current directory:
# every file under `test/lib/`, unchanged. `build.rb` runs it on CRuby, which
# is what `suite.txt` holds, and `tests/zeitwerk.rs` on Rosicler.
#
# How each test ended goes to the file `ZEITWERK_SUITE_RESULTS` names, one
# `<mark> <Class>#<test>` line each: `.` passed, `S` skipped, `F` failed, `E`
# an error. A failure's message follows on lines starting with a tab, for the
# reader of a run that differs.

files = Dir["test/lib/**/test_*.rb"].sort
abort "suite.rb: no tests under #{Dir.pwd}/test/lib" if files.empty?
files.each { |file| require File.expand_path(file) }

# Registered after the suite's helper, which has minitest-reporters put its
# own reporter in place of the ones there before it.
module ZeitwerkSuiteResults
  class Reporter < Minitest::AbstractReporter
    def initialize(path)
      super()
      @file = File.open(path, "w")
      @file.sync = true
    end

    def record(result)
      @file.write("#{result.result_code} #{result.klass}##{result.name}\n")
      result.failures.each { |failure| @file.write(failure.message.gsub(/^/, "\t"), "\n") } unless result.passed?
    end
  end

  def self.minitest_plugin_init(_options)
    Minitest.reporter << Reporter.new(ENV.fetch("ZEITWERK_SUITE_RESULTS"))
  end
end
Minitest.extensions << ZeitwerkSuiteResults
