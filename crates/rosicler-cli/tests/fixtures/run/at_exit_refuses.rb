# An error Ruby cannot rescue, met as the program ends. Each case is run in a
# process of its own by tests/at_exit.rs; `boom` meets the error, and the
# `rescue` and the `ensure` around it see nothing of it.
def boom
  Regexp.new("b".encode("UTF-16BE"), Regexp::FIXEDENCODING).match?("a".encode("UTF-16BE"))
rescue Exception
  puts "rescued"
ensure
  puts "ensure"
end

case ARGV[0]
when "alone"
  at_exit { boom }
when "nested"
  at_exit { puts "outer"; at_exit { boom } }
when "more"
  at_exit { puts "first registered" }
  at_exit { puts "in"; boom; puts "not reached" }
  at_exit { puts "last registered" }
when "twice"
  at_exit { puts "between"; at_exit { boom } }
  at_exit { boom }
when "fiber"
  at_exit { puts "next" }
  at_exit { Fiber.new { boom }.resume }
when "thread"
  at_exit { puts "next" }
  at_exit { Thread.new { boom }.join }
when "trap"
  at_exit { puts "next" }
  trap(:EXIT) { boom }
when "END"
  END { boom }
when "status kept"
  at_exit { exit 3 }
  at_exit { boom }
when "status zero"
  at_exit { exit 0 }
  at_exit { boom }
when "status before"
  at_exit { boom }
  exit 3
when "fork"
  Process.wait(fork { at_exit { boom } })
  puts $?.exitstatus
when "program"
  # What Minitest's autorun does when its suite passed.
  at_exit { puts "suite passed"; exit true }
  boom
end
