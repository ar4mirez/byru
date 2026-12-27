# A constant's lookup tells modules apart by identity (#130), so one that
# defines `hash`, `==` or `eql?` for itself is looked in as any other.
module Own
  def self.hash(_) = 1
  def self.==(_) = raise("== called")
  def self.eql?(_) = raise("eql? called")
  autoload :Bar, File.join(__dir__, "own_hash_bar.rb")
end
p Own::Bar
begin
  Own::Nope
rescue NameError => e
  puts e.message
end
begin
  Own.const_get(:Nope)
rescue NameError => e
  puts e.message
end
