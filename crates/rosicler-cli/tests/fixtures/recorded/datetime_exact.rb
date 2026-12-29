# A Rational added to a Date or a DateTime, and a Time turned into a DateTime or
# copied by `Time.at`, keep what is smaller than a nanosecond (#130).
require "date"
d = DateTime.iso8601("2004-11-24T01:04:44.000-05:00")
r = 0.1.to_r/86400
[d + r, d - r, d + 0.1/86400, d + 1.0/3, d + Rational(1,3), d + Rational(1, 7), d - Rational(1,7), Date.new(2001,2,3) + Rational(1,7), Date.new(2001,2,3) + 0.3, d + 1e-9, d+Rational(1, 86400*10**12), d.new_offset(0) + Rational(1, 86400*10**12), d + 1e-15].each { |x| p x, x.ajd, x.day_fraction; p x.sec_fraction, x.to_time.subsec if DateTime === x }
x = d + r
p x == d + r, x <=> d, x.eql?(d + r), (x - d), x.iso8601(12), x.strftime("%N %L %s %Q"), Marshal.load(Marshal.dump(x)) == x, x.to_time.to_datetime.sec_fraction, x.new_offset("+03:00").sec_fraction, (x >> 1).sec_fraction, x.to_time.to_r
t = Time.at(0, Rational(1,3), :nsec)
p t.to_datetime.sec_fraction, t.to_datetime, Time.at(t) == t, Time.at(t).nsec, Time.at(t, in: "+01:00").subsec
p((d + Complex(1,0) rescue $!), (d + "1" rescue $!), (d + Float::NAN rescue $!.class))
