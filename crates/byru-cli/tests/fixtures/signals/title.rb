# `Process.setproctitle` and `$0 =`, as `ps` shows them. Each title is longer
# than this program's command line can be, so it runs on over the
# environment's strings, which `ENV` and a child must still read.
def shown = `ps -ww -o command= -p #{$$}`.strip

LONG = "rosicler-title " + "x" * 700
name = $0
before = ENV.to_h
p Process.setproctitle(LONG).equal?(LONG), shown == LONG, $0 == name
Process.setproctitle("short")
p shown
p ENV.to_h == before, `echo $ROSICLER_TITLE_PROBE`
ENV["ROSICLER_TITLE_PROBE"] = "changed"
p `echo $ROSICLER_TITLE_PROBE`
$0 = LONG + "$0"
p shown == LONG + "$0", $0 == LONG + "$0"
Process.wait(fork { Process.setproctitle("the child"); p shown })
p shown == $0
[nil, "a\0b"].each { |bad| Process.setproctitle(bad) rescue puts "#{$!.class}: #{$!.message}" }
