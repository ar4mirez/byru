File.open(ENV.fetch("ROSICLER_TEST_LOG"), "a") { |log| log.write("spec #{Process.pid} a_spec.rb #{HELPER_PID}\n") }
require "spec_helper"

RSpec.describe("a") { it("passes") { true } }
