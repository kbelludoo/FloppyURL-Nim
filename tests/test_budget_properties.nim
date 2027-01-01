import std/[strutils,json,unicode,random]
import ../src/buscador
var rng = initRand(20270101)
let (_, locale, _) = parseLocaleBusca("br","pt-BR")
let tokens = ["A", "ç", "中", "😀", "\x01", "\x00", "\"", "\\"]
proc field(n:int):string =
  for _ in 0..<n: result.add tokens[rng.rand(tokens.high)]
var count=0
for i in 0..<80:
  let budget = [100, 200, 399, 400, 401, 512, 1000, 4096, 19999, 20000][i mod 10]
  let q = field(rng.rand(600))
  var items: seq[ResultadoPesquisa] = @[]
  for j in 0..<rng.rand(0..5):
    items.add ResultadoPesquisa(item:SearchItem(title:field(rng.rand(1000)),snippet:field(rng.rand(5500)),url:"https://example.invalid/" & $j & repeat("x",rng.rand(0..2400))),status:field(35),texto:field(rng.rand(6500)),erro:field(rng.rand(600)),bytesPagina:rng.rand(100000))
  let x = pesquisaToJson(q,locale,items,budget)
  let s = $x
  doAssert s.len<=budget, $budget & " -> " & $s.len
  doAssert x["bytes_resposta"].getInt == s.len
  doAssert validateUtf8(s)== -1
  doAssert parseJson(s)==x
  doAssert $pesquisaToJson(q,locale,items,budget)==s
  if x.hasKey("resultados"):
    doAssert x["total_original"].getInt==items.len
    doAssert x["total_resultados"].getInt+x["resultados_omitidos"].getInt==items.len
    doAssert x["resultados"].len==x["total_resultados"].getInt
    for elem in x["resultados"]:
      var found=false
      for orig in items:
        if orig.item.url==elem["url"].getStr: found=true
      doAssert found
  count.inc
echo count," randomized budgets passed"
