##! Adler-32 (RFC 1950) over bytes: the checksum of a zlib stream.

const MODULUS = 65521
# The largest run that cannot overflow before the sums are reduced.
const NMAX = 5552

## The Adler-32 checksum of data, from the standard initial value.
export pure compute(data: Bytes) -> Int {
  var low = 1
  var high = 0
  var since = 0
  for byte in data {
    low += byte
    high += low
    since += 1
    if since == NMAX {
      low = low % MODULUS
      high = high % MODULUS
      since = 0
    }
  }
  low = low % MODULUS
  high = high % MODULUS
  high * 65536 + low
}
