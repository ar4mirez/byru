# A constant's name starts with a capital of any alphabet, or a titlecase
# letter (#130).
def try
  p yield
rescue NameError, ArgumentError => e
  puts "#{e.class}: #{e.message}"
end

autoload :Ωmega, File.join(__dir__, "non_ascii_omega.rb")
try { Ωmega }
try { Object.const_get(:Ωmega) }
try { Object.const_get("::Ωmega") }
try { Object.autoload(:ωmega, "x") }
try { Object.autoload(:"A-b", "x") }
%w[É Ж Ⅷ Ⓐ Ǆ ǅ ǆ ß é あ Ω1 Ω-].each { |name| try { [name, Object.const_defined?(name)] } }
try { Object.const_defined?("É".encode("ISO-8859-1")) }
try { Object.const_defined?("Vπ".b) }
try { Struct.new("Ωmega", :a).name }
try { Struct.new("ωmega", :a) }
%w[Ωmega A::Ω ::Ω ǅ ωmega A::ω].each { |name| try { Module.new.set_temporary_name(name) } }
