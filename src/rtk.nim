## Result Token Kompressor (RTK) in pure Nim
## Zero-regex single-pass linear scanner with ORC memory management.

import std/[strutils]

proc isAlphaAscii(c: char): bool {.inline.} =
  (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')

proc isHexAscii(c: char): bool {.inline.} =
  (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')

## Ultra-fast ANSI sequence stripping using linear byte scanner
proc stripAnsi*(input: string): string =
  if input.len == 0:
    return ""
  
  result = newStringOfCap(input.len)
  var i = 0
  let n = input.len

  while i < n:
    if input[i] == '\x1b' and i + 1 < n and input[i + 1] == '[':
      i += 2
      while i < n:
        let c = input[i]
        i += 1
        if isAlphaAscii(c):
          break
    else:
      result.add(input[i])
      i += 1

## Check if line starts with git index header: index <hex>..<hex> [mode]
proc isGitIndexHeader*(line: string): bool {.inline.} =
  if not line.startsWith("index "):
    return false
  
  var i = 6
  let n = line.len
  var h1Count = 0
  while i < n and isHexAscii(line[i]):
    h1Count += 1
    i += 1
  
  if h1Count < 7 or i + 2 >= n or line[i] != '.' or line[i+1] != '.':
    return false
  
  i += 2
  var h2Count = 0
  while i < n and isHexAscii(line[i]):
    h2Count += 1
    i += 1
  
  if h2Count < 7:
    return false
  
  if i == n:
    return true
  
  if line[i] == ' ':
    i += 1
    while i < n and line[i] in {'0'..'9'}:
      i += 1
    return i == n
  
  return false

## Lossless RTK (Result Token Kompressor)
proc compressToolOutput*(input: string): string =
  if input.len == 0:
    return ""

  let noAnsi = stripAnsi(input)
  var cleanedLines: seq[string] = @[]

  for line in noAnsi.splitLines():
    var endIdx = line.len - 1
    while endIdx >= 0 and line[endIdx] in {' ', '\t', '\r'}:
      dec(endIdx)
    
    let trimmed = if endIdx >= 0: line[0..endIdx] else: ""

    if not isGitIndexHeader(trimmed):
      cleanedLines.add(trimmed)

  let joined = cleanedLines.join("\n")

  # Collapse 3+ newlines to 2 (\n\n)
  var collapsed = newStringOfCap(joined.len)
  var newlineCount = 0

  for c in joined:
    if c == '\n':
      newlineCount += 1
      if newlineCount <= 2:
        collapsed.add('\n')
    else:
      newlineCount = 0
      collapsed.add(c)

  result = collapsed.strip()
