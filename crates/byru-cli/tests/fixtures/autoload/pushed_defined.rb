# `defined?` of an autoload whose file is pushed to `$LOADED_FEATURES`, before
# and after something asks about the autoload.
module M; autoload :C, "/no/such/pushed_defined_c"; end
$" << "/no/such/pushed_defined_c.rb"
p defined?(M::C)
p M.autoload?(:C)
p defined?(M::C)
