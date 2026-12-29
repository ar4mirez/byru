def ran(file)
  File.open(ENV.fetch("ROSICLER_TEST_LOG"), "a") { |log| log.write("file #{Process.pid} #{File.basename(file)}\n") }
end
