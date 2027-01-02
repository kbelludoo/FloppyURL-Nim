import std/[strutils, os]
import sha256
const CacheSchema = "floppy.snapshot-answer-cache.v1"
proc hexKey(s:string):bool =
  s.len==64 and s.allCharsInSet({'0'..'9','a'..'f'})

proc cacheKey(pin,scope,raw:string):string =
  result=computeSHA256(CacheSchema & "\0" & pin & "\0" & scope & "\0" & raw)
proc live(created,now,ttl:int64):bool =
  not (created<0 or created>now or now-created>=ttl)
for line in stdin.lines:
  let p=line.split('|')
  case p[0]
  of "key": echo cacheKey(p[1],p[2],p[3].parseHexStr)
  of "hex": echo hexKey(p[1].parseHexStr)
  of "ttl": echo live(p[1].parseBiggestInt,p[2].parseBiggestInt,p[3].parseBiggestInt)
  else: quit(2)

