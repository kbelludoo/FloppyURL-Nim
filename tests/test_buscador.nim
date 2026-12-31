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
  "/search?q=" in PocketBuscaHtml and "/pack?url=" in PocketBuscaHtml)
check("ui sem servico de terceiro",
  "jina" notin PocketBuscaHtml and "allorigins" notin PocketBuscaHtml and
  "corsproxy" notin PocketBuscaHtml)

if falhas > 0:
  echo falhas, " falhas"
  quit(1)
echo "TODOS OS TESTES DO BUSCADOR PASSARAM"
