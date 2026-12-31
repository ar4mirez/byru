# error_highlight: Byru's own, in place of the gem's `error_highlight.rb` and
# `base.rb`. Its version and its formatter are the gem's, in `stdlib/`.
#
# ponytail: `spot` finds no spot. The gem asks `RubyVM::AbstractSyntaxTree` for
# the node a backtrace location is at, and Byru's locations have a line and no
# column. Keep the node's id beside the line in a body's line table, answer it
# from `Thread::Backtrace::Location`, and the gem's own `Spotter` can take it
# from there over `require "prism"`.
#
# The gem also prepends `ErrorHighlight::CoreExt` to `NameError`, `TypeError`
# and `ArgumentError`, whose `detailed_message` appends the snippet of the spot.
# There is none to append, so the exceptions are left as they are.
require "error_highlight/version"
require "error_highlight/formatter"

module ErrorHighlight
  # The columns of the code where an exception was raised, or nil for no spot
  # found, which is always the answer here (see above). The arguments are the
  # gem's: `point_type:` and `backtrace_location:`, and it ignores any other.
  def self.spot(obj, **opts)
    case obj
    when Exception
      nil
    else
      # A node of the program's own making, which the gem can find a spot in.
      return nil if defined?(::Prism::Node) && ::Prism::Node === obj

      raise TypeError, "Exception is expected"
    end
  end
end
