## SHA-256 implementation in pure Nim (RFC 6234)
## Zero external dependencies.

type
  SHA256Context* = object
    state: array[8, uint32]
    count: uint64
    buffer: array[64, uint8]

const
  K: array[64, uint32] = [
    0x428a2f98'u32, 0x71374491'u32, 0xb5c0fbcf'u32, 0xe9b5dba5'u32,
    0x3956c25b'u32, 0x59f111f1'u32, 0x923f82a4'u32, 0xab1c5ed5'u32,
    0xd807aa98'u32, 0x12835b01'u32, 0x243185be'u32, 0x550c7dc3'u32,
    0x72be5d74'u32, 0x80deb1fe'u32, 0x9bdc06a7'u32, 0xc19bf174'u32,
    0xe49b69c1'u32, 0xefbe4786'u32, 0x0fc19dc6'u32, 0x240ca1cc'u32,
    0x2de92c6f'u32, 0x4a7484aa'u32, 0x5cb0a9dc'u32, 0x76f988da'u32,
    0x983e5152'u32, 0xa831c66d'u32, 0xb00327c8'u32, 0xbf597fc7'u32,
    0xc6e00bf3'u32, 0xd5a79147'u32, 0x06ca6351'u32, 0x14292967'u32,
    0x27b70a85'u32, 0x2e1b2138'u32, 0x4d2c6dfc'u32, 0x53380d13'u32,
    0x650a7354'u32, 0x766a0abb'u32, 0x81c2c92e'u32, 0x92722c85'u32,
    0xa2bfe8a1'u32, 0xa81a664b'u32, 0xc24b8b70'u32, 0xc76c51a3'u32,
    0xd192e819'u32, 0xd6990624'u32, 0xf40e3585'u32, 0x106aa070'u32,
    0x19a4c116'u32, 0x1e376c08'u32, 0x2748774c'u32, 0x34b0bcb5'u32,
    0x391c0cb3'u32, 0x4ed8aa4a'u32, 0x5b9cca4f'u32, 0x682e6ff3'u32,
    0x748f82ee'u32, 0x78a5636f'u32, 0x84c87814'u32, 0x8cc70208'u32,
    0x90befffa'u32, 0xa4506ceb'u32, 0xbef9a3f7'u32, 0xc67178f2'u32
  ]

template rotr(x: uint32, n: int): uint32 =
  (x shr n) or (x shl (32 - n))

template ch(x, y, z: uint32): uint32 =
  (x and y) xor ((not x) and z)

template maj(x, y, z: uint32): uint32 =
  (x and y) xor (x and z) xor (y and z)

template sigma0(x: uint32): uint32 =
  rotr(x, 2) xor rotr(x, 13) xor rotr(x, 22)

template sigma1(x: uint32): uint32 =
  rotr(x, 6) xor rotr(x, 11) xor rotr(x, 25)

template gamma0(x: uint32): uint32 =
  rotr(x, 7) xor rotr(x, 18) xor (x shr 3)

template gamma1(x: uint32): uint32 =
  rotr(x, 17) xor rotr(x, 19) xor (x shr 10)

proc initSHA256*(ctx: var SHA256Context) =
  ctx.state[0] = 0x6a09e667'u32
  ctx.state[1] = 0xbb67ae85'u32
  ctx.state[2] = 0x3c6ef372'u32
  ctx.state[3] = 0xa54ff53a'u32
  ctx.state[4] = 0x510e527f'u32
  ctx.state[5] = 0x9b05688c'u32
  ctx.state[6] = 0x1f83d9ab'u32
  ctx.state[7] = 0x5be0cd19'u32
  ctx.count = 0

proc transform(ctx: var SHA256Context, data: ptr UncheckedArray[uint8]) =
  var w: array[64, uint32]
  for i in 0..15:
    w[i] = (uint32(data[i * 4]) shl 24) or
           (uint32(data[i * 4 + 1]) shl 16) or
           (uint32(data[i * 4 + 2]) shl 8) or
           (uint32(data[i * 4 + 3]))

  for i in 16..63:
    w[i] = gamma1(w[i - 2]) + w[i - 7] + gamma0(w[i - 15]) + w[i - 16]

  var a = ctx.state[0]
  var b = ctx.state[1]
  var c = ctx.state[2]
  var d = ctx.state[3]
  var e = ctx.state[4]
  var f = ctx.state[5]
  var g = ctx.state[6]
  var h = ctx.state[7]

  for i in 0..63:
    let t1 = h + sigma1(e) + ch(e, f, g) + K[i] + w[i]
    let t2 = sigma0(a) + maj(a, b, c)
    h = g
    g = f
    f = e
    e = d + t1
    d = c
    c = b
    b = a
    a = t1 + t2

  ctx.state[0] += a
  ctx.state[1] += b
  ctx.state[2] += c
  ctx.state[3] += d
  ctx.state[4] += e
  ctx.state[5] += f
  ctx.state[6] += g
  ctx.state[7] += h

proc update*(ctx: var SHA256Context, data: openArray[uint8]) =
  var idx = int(ctx.count and 0x3f)
  ctx.count += uint64(data.len)

  var inIdx = 0
  var inLen = data.len

  if idx > 0 and (idx + inLen) >= 64:
    let need = 64 - idx
    copyMem(addr ctx.buffer[idx], unsafeAddr data[inIdx], need)
    transform(ctx, cast[ptr UncheckedArray[uint8]](addr ctx.buffer[0]))
    inIdx += need
    inLen -= need
    idx = 0

  while inLen >= 64:
    transform(ctx, cast[ptr UncheckedArray[uint8]](unsafeAddr data[inIdx]))
    inIdx += 64
    inLen -= 64

  if inLen > 0:
    copyMem(addr ctx.buffer[idx], unsafeAddr data[inIdx], inLen)

proc finish*(ctx: var SHA256Context, digest: var array[32, uint8]) =
  var pad: array[64, uint8]
  pad[0] = 0x80'u8

  let bitLen = ctx.count * 8'u64
  var lenBytes: array[8, uint8]
  for i in 0..7:
    lenBytes[7 - i] = uint8((bitLen shr (i * 8)) and 0xff'u64)

  let idx = int(ctx.count and 0x3f)
  let padLen = if idx < 56: 56 - idx else: 120 - idx

  update(ctx, pad.toOpenArray(0, padLen - 1))
  update(ctx, lenBytes)

  for i in 0..7:
    digest[i * 4] = uint8((ctx.state[i] shr 24) and 0xff'u32)
    digest[i * 4 + 1] = uint8((ctx.state[i] shr 16) and 0xff'u32)
    digest[i * 4 + 2] = uint8((ctx.state[i] shr 8) and 0xff'u32)
    digest[i * 4 + 3] = uint8(ctx.state[i] and 0xff'u32)

proc computeSHA256*(data: string): string =
  var ctx: SHA256Context
  initSHA256(ctx)
  if data.len > 0:
    update(ctx, cast[seq[uint8]](data))
  var digest: array[32, uint8]
  finish(ctx, digest)
  
  const hexChars = "0123456789abcdef"
  result = newString(64)
  for i in 0..31:
    result[i * 2] = hexChars[int((digest[i] shr 4) and 0x0f)]
    result[i * 2 + 1] = hexChars[int(digest[i] and 0x0f)]
