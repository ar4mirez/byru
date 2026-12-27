$seen << [:outer, features]
$seen << [:self, require("outer")]
require "inner"
$seen << [:outer_end, features]
