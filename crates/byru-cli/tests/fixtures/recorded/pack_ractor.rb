# Ractors packing and unpacking at once, one of them asked for an Integer.
class Seven; def to_int = 7; end
made = 3.times.map do |n|
  Ractor.new(n) do |n|
    200.times.map { |i| [n, i, Seven.new, "r#{n}"].pack("CNnm0", buffer: +"b").unpack("aCNnm0") }.uniq.size.then do |size|
      [size, [n, 2**65, "q"].pack("wwZ*").unpack("w2Z*"), ("ab" * 50).unpack1("a4", offset: n)]
    end
  end
end
p made.map(&:value)
