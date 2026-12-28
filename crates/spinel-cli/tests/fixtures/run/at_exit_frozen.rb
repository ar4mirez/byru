# `Kernel` frozen, or `$stderr` broken, before the program ends. Each case is
# run in a process of its own by tests/at_exit.rs.
case ARGV[0]
when "alone"
  Kernel.freeze
  puts "a"
when "block"
  at_exit { puts "block" }
  Kernel.freeze
  puts "a"
when "status"
  at_exit { puts "block" }
  Kernel.freeze
  exit 3
when "raise"
  Kernel.freeze
  at_exit { puts "late" }
  raise "x"
when "END"
  Kernel.freeze
  2.times { END { puts "end" } }
  puts "a"
when "stderr"
  at_exit { puts "left" }
  at_exit { raise "x" }
  broken = Object.new
  def broken.write(*) = raise("no")
  $stderr = broken
end
