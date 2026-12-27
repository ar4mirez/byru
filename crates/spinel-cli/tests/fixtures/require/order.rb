# A file is in `$LOADED_FEATURES` once it has loaded, so after those it
# required (#130), and requiring it from within answers false meanwhile.
$LOAD_PATH.unshift File.join(__dir__, "order")
$seen = []
def features = $LOADED_FEATURES.grep(%r{/order/}).map { |path| File.basename(path, ".rb") }

p require("outer")
puts $seen.map(&:inspect)
p features, require("outer"), require("inner")

$seen.clear
$fail = true
begin
  require "fails"
rescue RuntimeError => e
  p e.message
end
p features
$fail = false
p require("fails"), require("fails"), features
puts $seen.map(&:inspect)
