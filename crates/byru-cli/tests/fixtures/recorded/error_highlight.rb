# `ErrorHighlight` before a program, and what `spot` makes of its arguments,
# in cases where CRuby finds no spot either.
puts defined?(ErrorHighlight).inspect, ErrorHighlight.class
puts require("error_highlight").inspect
puts ErrorHighlight.singleton_methods.sort.inspect
puts ErrorHighlight.method(:spot).arity
puts ErrorHighlight::VERSION, ErrorHighlight.formatter.inspect
spot = { first_lineno: 1, first_column: 4, last_lineno: 1, last_column: 7, snippet: "nil.foo\n" }
puts ErrorHighlight.formatter.message_for(spot)
def answer
  yield.inspect
rescue Exception => e
  "#{e.class}: #{e.message.lines.first}"
end
error = NameError.new("never raised")
puts "never raised: #{answer { ErrorHighlight.spot(error) }}"
puts "never raised, args: #{answer { ErrorHighlight.spot(error, point_type: :args) }}"
raised = begin; raise "x"; rescue => e; e; end
puts "not a location: #{answer { ErrorHighlight.spot(raised, backtrace_location: 5) }}"
puts "no location: #{answer { ErrorHighlight.spot(error, backtrace_location: nil) }}"
puts "another option: #{answer { ErrorHighlight.spot(error, other: 1) }}"
puts "nothing: #{answer { ErrorHighlight.spot }}"
puts "two: #{answer { ErrorHighlight.spot(error, error) }}"
puts "a hash: #{answer { ErrorHighlight.spot(error, {}) }}"
require "prism"
puts "not an exception: #{answer { ErrorHighlight.spot(5) }}"
evaled = begin; eval("nil.foo"); rescue => e; e; end
puts "eval: #{answer { ErrorHighlight.spot(evaled) }}"
puts evaled.message, evaled.detailed_message(highlight: false)
begin
  [].first(1, 2)
rescue ArgumentError => e
  puts e.detailed_message(highlight: false, error_highlight: false)
end
