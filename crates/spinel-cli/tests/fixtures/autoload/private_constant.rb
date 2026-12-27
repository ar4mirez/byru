# A file an autoload runs may make its constant private (#130). The reference
# that ran it sees what one made afterwards sees: `A::B` and `::B` are refused,
# a lexical reference and `const_get` are not.
def try
  p yield
rescue NameError => e
  puts "#{e.class}: #{e.message}"
end

files = File.join(__dir__, "private")
module Qualified; end
Qualified.autoload :X, "#{files}/x.rb"
2.times { try { Qualified::X } }
try { Qualified.const_get(:X) }

module ByPath; end
ByPath.autoload :X, "#{files}/path.rb"
2.times { try { Object.const_get("ByPath::X") } }

module Missing; end
Missing.autoload :X, "#{files}/missing.rb"
try { Missing::X }

module Included; end
Included.autoload :Y, "#{files}/inherited.rb"
class Including; include Included; end
try { Including::Y }
try { Including.const_get(:Y) }

autoload :TopLevel, "#{files}/top.rb"
2.times { try { ::TopLevel } }
try { TopLevel }
