## Pure Nim Deflate Compressor (RFC 1951), zero dependencies.
## LZ77 (hash chains, janela 32K) + Huffman fixo, como o flate do Go
## original fazia. Antes emitia blocos stored (sem comprimir nada).

type
  BitWriter* = object
    buffer*: seq[uint8]
    bitBuf*: uint32
    bitCount*: int

proc initBitWriter*(): BitWriter =
  BitWriter(buffer: @[], bitBuf: 0, bitCount: 0)

proc writeBits*(bw: var BitWriter, bits: uint32, count: int) =
  bw.bitBuf = bw.bitBuf or (bits shl bw.bitCount)
  bw.bitCount += count
  while bw.bitCount >= 8:
    bw.buffer.add(uint8(bw.bitBuf and 0xff))
    bw.bitBuf = bw.bitBuf shr 8
    bw.bitCount -= 8

proc flushBits*(bw: var BitWriter) =
  if bw.bitCount > 0:
    bw.buffer.add(uint8(bw.bitBuf and 0xff))
    bw.bitBuf = 0
    bw.bitCount = 0

proc writeHuffman(bw: var BitWriter, code: uint32, count: int) =
  ## Codigo Huffman entra com o bit mais significativo primeiro.
  var rev: uint32 = 0
  for i in 0 ..< count:
    rev = (rev shl 1) or ((code shr i) and 1)
  bw.writeBits(rev, count)

proc litLenCode(sym: int): (uint32, int) =
  ## Tabela Huffman fixa RFC 1951 3.2.6.
  if sym <= 143: (uint32(0x30 + sym), 8)
  elif sym <= 255: (uint32(0x190 + sym - 144), 9)
  elif sym <= 279: (uint32(sym - 256), 7)
  else: (uint32(0xC0 + sym - 280), 8)

const
  LenBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
             35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
  LenExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
              3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
  DistBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
              257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
              8193, 12289, 16385, 24577]
  DistExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
               7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

proc writeMatch(bw: var BitWriter, length, dist: int) =
  var li = LenBase.len - 1
  while li > 0 and LenBase[li] > length:
    li -= 1
  let (code, bits) = litLenCode(257 + li)
  bw.writeHuffman(code, bits)
  if LenExtra[li] > 0:
    bw.writeBits(uint32(length - LenBase[li]), LenExtra[li])
  var di = DistBase.len - 1
  while di > 0 and DistBase[di] > dist:
    di -= 1
  bw.writeHuffman(uint32(di), 5)
  if DistExtra[di] > 0:
    bw.writeBits(uint32(dist - DistBase[di]), DistExtra[di])

proc compressDeflate*(input: openArray[uint8]): seq[uint8] =
  var bw = initBitWriter()
  bw.writeBits(1, 1) # BFINAL
  bw.writeBits(1, 2) # BTYPE = 01 (Huffman fixo)
  let n = input.len
  if n > 0:
    const HashSize = 1 shl 15
    var head = newSeq[int](HashSize)
    var prev = newSeq[int](n)
    for i in 0 ..< HashSize: head[i] = -1
    template hash3(i: int): int =
      let v = (uint32(input[i]) shl 16) xor (uint32(input[i + 1]) shl 8) xor
              uint32(input[i + 2])
      int((v * 0x9E3779B1'u32) shr 17) and (HashSize - 1)
    var i = 0
    while i < n:
      var bestLen = 0
      var bestDist = 0
      if i + 2 < n:
        let h = hash3(i)
        var cand = head[h]
        var tries = 0
        while cand >= 0 and i - cand <= 32768 and tries < 64:
          var l = 0
          while i + l < n and l < 258 and input[cand + l] == input[i + l]:
            l += 1
          if l >= 3 and l > bestLen:
            bestLen = l
            bestDist = i - cand
            if l >= 258: break
          cand = prev[cand]
          tries += 1
        prev[i] = head[h]
        head[h] = i
      if bestLen >= 3:
        bw.writeMatch(bestLen, bestDist)
        # indexa as posicoes puladas para matches futuros acharem contexto
        var j = i + 1
        while j < min(i + bestLen, n - 2):
          let h = hash3(j)
          prev[j] = head[h]
          head[h] = j
          j += 1
        i += bestLen
      else:
        let (code, bits) = litLenCode(int(input[i]))
        bw.writeHuffman(code, bits)
        i += 1
  let (endCode, endBits) = litLenCode(256)
  bw.writeHuffman(endCode, endBits)
  bw.flushBits()
  bw.buffer

proc compressDeflate*(input: string): seq[uint8] =
  compressDeflate(cast[seq[uint8]](input))
