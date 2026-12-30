# What `$!` is in each `at_exit` block: what ended the program, then what the
# block before raised, an `exit` included.
at_exit { p [:last, $!] }
at_exit { p [:registered_late, $!, $!.cause] }
at_exit do
  p [:after_exit, $!, $!.status]
  at_exit { p [:registered_inside, $!] }
  raise IOError, "from a block"
end
at_exit do
  p [:first, $!.class, $!.signm]
  exit 143 if SignalException === $!
end
raise SignalException, "SIGTERM"
