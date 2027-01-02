## Native offline direct reader from reviewed upstream exact source.
import std/[os,json,strutils]
import reader
when isMainModule:
  try:
    if commandLineParams() != @["--read"]: quit(2)
    let input=parseJson(readBounded(stdin))
    let answer=readSnapshot(input,proc(u:string):bool =
      (u.startsWith("https://public.example/") or u.startsWith("https://github.com/")) and u.len<=2048 and
      u.allCharsInSet({'a'..'z','A'..'Z','0'..'9','/',':','.','-','_','~'}) and
      not u.contains("/../") and not u.endsWith("/.."))
    stdout.writeLine($answer)
    if not answer["ok"].getBool: quit(1)
  except CatchableError:quit(2)
