module Missing
  X = 1
  private_constant :X
  def self.const_missing(name) = [:missing, name]
end
