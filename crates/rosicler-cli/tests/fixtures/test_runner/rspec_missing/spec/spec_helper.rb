# Never required: `rspec-core` is not installed here, so `rosicler test` stops
# at `require "rspec/core"`. A load is a line in the log.
File.open(ENV.fetch("ROSICLER_TEST_LOG"), "a") { |log| log.write("spec_helper #{Process.pid}\n") }
