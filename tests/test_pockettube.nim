## Testes do PocketTube (fotos + audio dentro do Floppy).
import std/[strutils, json]
import ../src/pockettube

var falhas = 0
proc check(nome: string, ok: bool) =
  echo (if ok: "OK   " else: "FALHA"), " ", nome
  if not ok: falhas += 1

check("id valido", validVideoId("WHyOHQ_GkNo"))
check("id curto fora", not validVideoId("abc"))
check("id com barra fora", not validVideoId("WHyOHQ/GkNo"))
check("id com injecao fora", not validVideoId("x;rm -rf /tmp"))

check("range aberto", validRangeHeader("bytes=100000-"))
check("range fechado", validRangeHeader("bytes=100000-199999"))
check("range sufixo", validRangeHeader("bytes=-500"))
check("range lixo fora", not validRangeHeader("bytes=abc-def"))
check("range multiplo fora", not validRangeHeader("bytes=0-10,20-30"))
check("range vazio fora", not validRangeHeader("bytes=-"))

let flat = """{"id":"WHyOHQ_GkNo","title":"Nim in 100 Seconds","channel":"Fireship","duration":155}
{"id":"invalido","title":"fora","duration":1}
{"id":"sxA-n5FGh1M","title":"Why Nim?","uploader":"Code With Cypert","duration":973}
linha de log qualquer
"""
let items = parseFlatItems(flat, 20)
check("flat devolve 2 validos", items.len == 2)
check("titulo e canal", items[0].title == "Nim in 100 Seconds" and
      items[0].channel == "Fireship")
check("uploader vira canal", items[1].channel == "Code With Cypert")
let js = itemsToJson(items)
check("json mini", js[0]["duration"].getInt() == 155 and
      "url" notin $js[0])

check("ui pocketTube embutida", "PocketTube" in PocketTubeHtml and
      "/tube/search" in PocketTubeHtml and
      "/tube/audio" in PocketTubeHtml)
check("foto mqdefault na grade", "mqdefault.jpg" in PocketTubeHtml)
check("sem servico de terceiro na ui",
      "allorigins" notin PocketTubeHtml and "corsproxy" notin PocketTubeHtml)

if falhas > 0:
  echo falhas, " falha(s)"
  quit(1)
echo "TODOS OS TESTES DO POCKETTUBE PASSARAM"
