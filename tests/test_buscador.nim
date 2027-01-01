## Testes do buscador PocketWeb portado do Go (SearchHandler + UI antiga).
import std/[strutils, json]
import ../src/buscador
import ../src/packager

var falhas = 0
proc check(nome: string, ok: bool) =
  echo (if ok: "OK   " else: "FALHA"), " ", nome
  if not ok: falhas += 1

# Amostra no formato real do Bing (li.b_algo, redirect ck/a com u=a1...).
let bing = """
<ol id="b_results">
<li class="b_algo" data-id="1"><div class="b_tpcn"><a href="https://www.bing.com/ck/a?u=a1aHR0cHM6Ly9uaW0tbGFuZy5vcmcv&amp;ntb=1">nim-lang.org</a></div>
<h2><a target="_blank" href="https://www.bing.com/ck/a?!&amp;&amp;p=abc&amp;u=a1aHR0cHM6Ly9uaW0tbGFuZy5vcmcv&amp;ntb=1"><strong>Nim</strong> Programming Language</a></h2>
<div class="b_caption"><p class="b_lineclamp2">Nim is a statically typed compiled systems programming language.</p></div></li>
<li class="b_algo" data-id="2"><h2><a href="https://pt.wikipedia.org/wiki/Nim_(linguagem_de_programa%C3%A7%C3%A3o)">Nim (linguagem de programa&#231;&#227;o) - Wikip&#233;dia</a></h2>
<p>Artigo sobre a linguagem Nim.</p></li>
<li class="b_ad"><h2><a href="https://anuncio.example.com">Anuncio fora</a></h2></li>
</ol>"""

let items = parseBingResults(bing)
check("bing devolve 2 resultados", items.len == 2)
check("titulo limpo", items[0].title == "Nim Programming Language")
check("redirect desembrulhado", items[0].url == "https://nim-lang.org/")
check("resumo presente", "statically typed" in items[0].snippet)
check("acentos decodificados", "programação" in items[1].title)
let js = searchItemsToJson(items)
check("json no formato do Go", js[0]["url"].getStr() == "https://nim-lang.org/")

check("uddg desembrulhado",
  unwrapSearchUrl("https://duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fx") ==
  "https://example.com/x")

let pesado = """<html><head><title>Teste</title><style>body{color:red}</style>
<script>alert(1)</script><link rel="stylesheet" href="/x.css"></head>
<body><h1>Ola</h1><img src="/foto-grande.jpg" alt="Foto da praca">
<p>Texto <a href="/proxima" onclick="rouba()">proxima pagina</a>
<a href="javascript:alert(1)">ruim</a></p><iframe src="https://ads.example"></iframe>
</body></html>"""
let leve = stripHeavy(pesado)
check("script fora", "alert(1)" notin leve)
check("estilo fora", "color:red" notin leve)
check("imagem vira alt", "[imagem: Foto da praca]" in leve)
check("link navegavel fica", """href="/proxima"""" in leve)
check("onclick fora", "onclick" notin leve)
check("javascript: fora", "javascript:" notin leve)
check("iframe fora", "ads.example" notin leve)

let pack = packHTML(pesado.repeat(20), "https://example.com/pagina")
check("boot_url pocket v2", pack.boot_url.startsWith(
  "https://kbelludoo.github.io/FloppyURL-Nim/#v2;deflate;[1/1];"))
check("comprimido menor que original", pack.compressed_bytes < pack.original_bytes)
check("ui de busca embutida", "Buscar e navegar com economia" in PocketBuscaHtml)
check("ui chama /search e /pack da mesma origem",
  "'/search?'" in PocketBuscaHtml and "/pack?url=" in PocketBuscaHtml)
check("ui sem servico de terceiro",
  "jina" notin PocketBuscaHtml and "allorigins" notin PocketBuscaHtml and
  "corsproxy" notin PocketBuscaHtml)

# --- pais/idioma da busca ---
let (okPadrao, locPadrao, _) = parseLocaleBusca("", "")
check("locale padrao br/pt-BR nao explicito",
  okPadrao and locPadrao.pais == "br" and locPadrao.idioma == "pt-BR" and
  not locPadrao.explicito)
let (okUs, locUs, _) = parseLocaleBusca("US", "en-us")
check("locale us/en-US normalizado",
  okUs and locUs.pais == "us" and locUs.idioma == "en-US" and
  locUs.explicito)
let (okSoPais, locSoPais, _) = parseLocaleBusca("pt", "")
check("so pais deriva idioma", okSoPais and locSoPais.idioma == "pt-PT")
let (okSoIdioma, locSoIdioma, _) = parseLocaleBusca("", "es-MX")
check("so idioma deriva pais", okSoIdioma and locSoIdioma.pais == "mx")
check("pais invalido recusado", not parseLocaleBusca("xx", "")[0])
check("pais longo recusado", not parseLocaleBusca("brasil", "")[0])
check("pais com injecao recusado",
  not parseLocaleBusca("br&cc=US", "")[0])
check("idioma invalido recusado", not parseLocaleBusca("", "xx-YY")[0])
check("idioma com injecao recusado",
  not parseLocaleBusca("", "pt-BR&mkt=en-US")[0])
let urlUs = bingSearchUrl("nim lang", locUs)
check("url do bing com mercado us/en-US",
  "cc=US" in urlUs and "setlang=en-US" in urlUs and "mkt=en-US" in urlUs and
  "q=nim+lang" in urlUs or "q=nim%20lang" in urlUs)
let urlPadrao = bingSearchUrl("nim", locPadrao)
check("url do bing padrao igual a historica",
  urlPadrao ==
  "https://www.bing.com/search?q=nim&cc=BR&setlang=pt-BR&mkt=pt-BR")

# --- pesquisa completa: formato, tetos e falha parcial ---
check("truncar utf8 nao parte acento",
  truncarUtf8("programação", 8) == "programa" and
  truncarUtf8("programação", 9) == "programaç")
let resultados = @[
  ResultadoPesquisa(
    item: SearchItem(title: "A", snippet: "trecho a",
                     url: "https://example.com/a"),
    status: "ok", texto: "texto da pagina a ".repeat(600),
    bytesPagina: 123456),
  ResultadoPesquisa(
    item: SearchItem(title: "B", snippet: "trecho b",
                     url: "http://127.0.0.1/admin"),
    status: "erro", erro: "alvo recusado: ip nao publico"),
  ResultadoPesquisa(
    item: SearchItem(title: "C", snippet: "trecho c",
                     url: "https://example.com/c"),
    status: "ok", texto: "texto da pagina c ".repeat(600),
    bytesPagina: 654321)]
let pesq = pesquisaToJson("nim", locUs, resultados)
check("pesquisa declara consulta/pais/idioma",
  pesq["consulta"].getStr() == "nim" and pesq["pais"].getStr() == "us" and
  pesq["idioma"].getStr() == "en-US" and
  pesq["total_resultados"].getInt() == 3)
check("pesquisa mantem falha parcial sem derrubar",
  pesq["resultados"][1]["status"].getStr() == "erro" and
  "recusado" in pesq["resultados"][1]["erro"].getStr() and
  pesq["resultados"][0]["status"].getStr() == "ok")
check("pesquisa texto por resultado <= 4000 caracteres",
  pesq["resultados"][0]["texto"].getStr().len <= 4000 and
  pesq["resultados"][2]["texto"].getStr().len <= 4000)
check("pesquisa resposta total <= 20000 bytes medidos",
  ($pesq).len <= 20000 and pesq["bytes_resposta"].getInt() == ($pesq).len)
check("ui tem pais/idioma e pesquisa completa",
  "id=\"pais\"" in PocketBuscaHtml and "id=\"idioma\"" in PocketBuscaHtml and
  "id=\"completa\"" in PocketBuscaHtml and "/pesquisa?n=3&" in PocketBuscaHtml)


# --- coordenacao #2: teto total com metadados enormes ---
let rawCoord2 = "<li class=\"b_algo\"><h2><a href=\"https://example.invalid/source\">Title</a></h2><p>" &
  repeat("x", 25000) & "</p></li>"
let itemsCoord2 = parseBingResults(rawCoord2)
let pesqCoord2 = pesquisaToJson("teste", locPadrao, @[
  ResultadoPesquisa(item: itemsCoord2[0], status: "ok",
                    texto: "conteúdo", bytesPagina: 8)])
check("coord2 fixture snippet 25000 cabe no teto",
  itemsCoord2.len == 1 and ($pesqCoord2).len <= MaxBytesPesquisa and
  pesqCoord2["bytes_resposta"].getInt() == ($pesqCoord2).len)
check("coord2 truncamento do trecho declarado",
  pesqCoord2["truncado"].getBool() and
  pesqCoord2["resultados"][0]["truncado"].getBool() and
  "trecho" in $pesqCoord2["resultados"][0]["campos_truncados"])

var muitos: seq[ResultadoPesquisa] = @[]
for i in 0 ..< 12:
  muitos.add(ResultadoPesquisa(
    item: SearchItem(title: repeat("Título 😀\u0001", 800),
                     snippet: repeat("trecho \"aspas\" \\ \u0002", 1200),
                     url: "https://example.com/" & $i),
    status: repeat("s", 200), texto: "",
    erro: repeat("erro ção \u0003", 1000), bytesPagina: i))
let pesqMuitos = pesquisaToJson(repeat("consulta 😀", 1000), locUs, muitos)
check("coord2 multiplos metadados unicode/controle cabem",
  ($pesqMuitos).len <= MaxBytesPesquisa and
  pesqMuitos["bytes_resposta"].getInt() == ($pesqMuitos).len and
  pesqMuitos["truncado"].getBool())
check("coord2 reducao/omissao explicita sem falsa completude",
  pesqMuitos["total_original"].getInt() == 12 and
  pesqMuitos["total_resultados"].getInt() +
    pesqMuitos["resultados_omitidos"].getInt() == 12)

let pesqUrlLonga = pesquisaToJson("teste", locPadrao, @[
  ResultadoPesquisa(
    item: SearchItem(title: "ok", snippet: "ok",
                     url: "https://example.com/" & repeat("a", 5000)),
    status: "ok", texto: "ok"),
  ResultadoPesquisa(
    item: SearchItem(title: "fica", snippet: "fica",
                     url: "https://example.com/fica"),
    status: "ok", texto: "fica")])
check("coord2 URL longa omitida, nunca truncada",
  pesqUrlLonga["resultados_omitidos"].getInt() == 1 and
  pesqUrlLonga["resultados"].len == 1 and
  pesqUrlLonga["resultados"][0]["url"].getStr() ==
    "https://example.com/fica" and
  pesqUrlLonga["bytes_resposta"].getInt() == ($pesqUrlLonga).len)

let pesqMinimo = pesquisaToJson("teste", locPadrao, resultados, 200)
check("coord2 orcamento minimo controlado e exato",
  ($pesqMinimo).len <= 200 and
  pesqMinimo["bytes_resposta"].getInt() == ($pesqMinimo).len)
let pesqInviavel = pesquisaToJson("teste", locPadrao, resultados, 100)
check("coord2 orcamento inviavel vira erro controlado",
  pesqInviavel["erro"].getStr() == "limite_bytes_insuficiente" and
  ($pesqInviavel).len <= 100 and
  pesqInviavel["bytes_resposta"].getInt() == ($pesqInviavel).len)
check("coord2 search historico sem parametros inalterado",
  searchItemsToJson(items)[0]["title"].getStr() ==
    "Nim Programming Language")

if falhas > 0:
  echo falhas, " falhas"
  quit(1)
echo "TODOS OS TESTES DO BUSCADOR PASSARAM"
