## Buscador PocketWeb portado da implementacao que ja funcionava no repo
## original em Go (kbelludoo/FloppyURL, pkg/server/server.go SearchHandler
## + Website/index.html executarBusca/abrirSiteRemoto):
##   busca -> JSON [{title, snippet, url}] -> clique -> /pack?url=
##   -> boot_url comprimida -> visualizador -> link interno repete o ciclo.
## Fonte de busca: Bing (mesma do Go), com cc/setlang pt-BR; o link de
## redirect do Bing (ck/a, parametro u=a1<base64url>) e desembrulhado aqui,
## como a UI antiga desembrulhava o do DuckDuckGo.
## Sem dependencia externa, Nim puro.

import std/[strutils, base64, json, uri]

type
  SearchItem* = object
    title*: string
    snippet*: string
    url*: string

proc decodeEntities*(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i)
      if semi > i and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        case ent
        of "amp": result.add('&'); i = semi + 1; continue
        of "lt": result.add('<'); i = semi + 1; continue
        of "gt": result.add('>'); i = semi + 1; continue
        of "quot": result.add('"'); i = semi + 1; continue
        of "apos", "#39": result.add('\''); i = semi + 1; continue
        of "nbsp": result.add(' '); i = semi + 1; continue
        else:
          var code = -1
          try:
            if ent.startsWith("#x") or ent.startsWith("#X"):
              code = parseHexInt(ent[2..^1])
            elif ent.startsWith("#"):
              code = parseInt(ent[1..^1])
          except CatchableError:
            code = -1
          if code > 0 and code < 0x110000:
            # UTF-8 manual (acentos do Bing vem como &#227; etc.)
            if code < 0x80:
              result.add(char(code))
            elif code < 0x800:
              result.add(char(0xC0 or (code shr 6)))
              result.add(char(0x80 or (code and 0x3F)))
            elif code < 0x10000:
              result.add(char(0xE0 or (code shr 12)))
              result.add(char(0x80 or ((code shr 6) and 0x3F)))
              result.add(char(0x80 or (code and 0x3F)))
            else:
              result.add(char(0xF0 or (code shr 18)))
              result.add(char(0x80 or ((code shr 12) and 0x3F)))
              result.add(char(0x80 or ((code shr 6) and 0x3F)))
              result.add(char(0x80 or (code and 0x3F)))
            i = semi + 1
            continue
    result.add(s[i])
    i += 1

proc cleanTags*(s: string): string =
  ## Equivalente ao cleanTags do Go: tira tags, decodifica, colapsa espaco.
  var raw = newStringOfCap(s.len)
  var inTag = false
  for c in s:
    if c == '<': inTag = true
    elif c == '>': inTag = false; raw.add(' ')
    elif not inTag: raw.add(c)
  result = decodeEntities(raw).splitWhitespace().join(" ")

proc unwrapSearchUrl*(url: string): string =
  ## Desembrulha redirect de buscador: Bing ck/a?u=a1<base64url> e
  ## DuckDuckGo l/?uddg=<url codificada> (comportamento da UI antiga).
  let decoded = decodeEntities(url)
  for (k, v) in decodeQuery(parseUri(decoded).query):
    if k == "uddg" and v.len > 0:
      return v
    if k == "u" and v.len > 2 and v.startsWith("a1"):
      var b64 = v[2..^1].replace('-', '+').replace('_', '/')
      while b64.len mod 4 != 0:
        b64.add('=')
      try:
        let target = decode(b64)
        if target.startsWith("http://") or target.startsWith("https://"):
          return target
      except CatchableError:
        discard
  decoded

proc hrefOf(blockHtml: string, start: int): (string, int) =
  ## (href, posicao depois do '>') do primeiro <a ... href= a partir de start.
  let lower = blockHtml.toLowerAscii()
  var i = lower.find("<a", start)
  while i >= 0:
    let gt = blockHtml.find('>', i)
    if gt < 0: return ("", -1)
    let tag = blockHtml[i .. gt]
    let hpos = tag.toLowerAscii().find("href=")
    if hpos >= 0:
      var j = hpos + 5
      if j < tag.len and tag[j] in {'"', '\''}:
        let q = tag[j]
        let e = tag.find(q, j + 1)
        if e > j:
          return (tag[j + 1 ..< e], gt + 1)
      else:
        var e = j
        while e < tag.len and tag[e] notin {' ', '>'}:
          e += 1
        return (tag[j ..< e], gt + 1)
    i = lower.find("<a", gt)
  ("", -1)

proc parseBingResults*(body: string, maxItems: int = 10): seq[SearchItem] =
  ## Porte do SearchHandler em Go: <li class="b_algo">, titulo/link do
  ## <h2><a>, resumo do primeiro <p>, no maximo 10, fora bing.com.
  let lower = body.toLowerAscii()
  var pos = 0
  while result.len < maxItems:
    let li = lower.find("b_algo", pos)
    if li < 0: break
    let nextLi = lower.find("b_algo", li + 6)
    let blockEnd = if nextLi < 0: body.len else: nextLi
    let blk = body[li ..< blockEnd]
    let blkLower = blk.toLowerAscii()
    let h2 = blkLower.find("<h2")
    if h2 >= 0:
      let (href, afterTag) = hrefOf(blk, h2)
      if href.len > 0 and afterTag > 0:
        let closeA = blkLower.find("</a>", afterTag)
        if closeA > afterTag:
          let title = cleanTags(blk[afterTag ..< closeA])
          var snippet = ""
          let pStart = blkLower.find("<p", closeA)
          if pStart >= 0:
            let pGt = blk.find('>', pStart)
            let pClose = blkLower.find("</p>", pStart)
            if pGt > pStart and pClose > pGt:
              snippet = cleanTags(blk[pGt + 1 ..< pClose])
          let target = unwrapSearchUrl(href)
          if title.len > 0 and target.startsWith("http") and
             "bing.com" notin target:
            result.add(SearchItem(title: title, snippet: snippet, url: target))
    pos = li + 6

proc searchItemsToJson*(items: seq[SearchItem]): JsonNode =
  result = newJArray()
  for it in items:
    result.add(%*{"title": it.title, "snippet": it.snippet, "url": it.url})

# ------------------------------------------------- pais/idioma da busca
# Conceito inspirado no croacia-mvp (busca com pais/idioma + leitura
# estruturada numa chamada); implementacao propria, sem codigo de la.

type
  LocaleBusca* = object
    pais*: string     # 2 letras minusculas, ex.: "br"
    idioma*: string   # ex.: "pt-BR" ou "es"
    explicito*: bool  # true se o cliente pediu pais e/ou idioma

  ResultadoPesquisa* = object
    item*: SearchItem
    status*: string   # "ok", "sem_texto" ou "erro"
    texto*: string    # texto miniaturizado da pagina (teto aplicado)
    erro*: string     # motivo curto quando status != "ok"
    bytesPagina*: int # bytes da pagina original buscada (0 se falhou)

const PaisesValidos = [
  "ar", "at", "au", "be", "bg", "bo", "br", "ca", "ch", "cl", "cn", "co",
  "cr", "cz", "de", "dk", "do", "ec", "eg", "es", "fi", "fr", "gb", "gr",
  "gt", "hk", "hr", "hu", "id", "ie", "il", "in", "it", "jp", "kr", "mx",
  "my", "ng", "nl", "no", "nz", "pa", "pe", "ph", "pl", "pt", "py", "ro",
  "ru", "sa", "se", "sg", "sk", "th", "tr", "tw", "ua", "us", "uy", "ve",
  "vn", "za"]

const IdiomasValidos = [
  "ar", "ar-SA", "bg", "cs", "da", "de", "de-DE", "el", "en", "en-AU",
  "en-CA", "en-GB", "en-IN", "en-US", "es", "es-AR", "es-CL", "es-CO",
  "es-ES", "es-MX", "fi", "fr", "fr-CA", "fr-FR", "he", "hi", "hr", "hu",
  "id", "it", "it-IT", "ja", "ko", "ms", "nl", "nl-NL", "no", "pl",
  "pt-BR", "pt-PT", "ro", "ru", "sk", "sv", "th", "tr", "uk", "vi",
  "zh-CN", "zh-TW"]

proc idiomaPadraoDoPais(pais: string): string =
  case pais
  of "br": "pt-BR"
  of "pt": "pt-PT"
  of "us", "gb", "au", "ca", "ie", "nz", "in", "sg", "za": "en-US"
  of "es", "mx", "ar", "cl", "co", "pe", "uy", "py", "bo", "ec", "ve",
     "gt", "cr", "pa", "do": "es-ES"
  of "fr", "be", "ch": "fr-FR"
  of "de", "at": "de-DE"
  of "it": "it-IT"
  of "jp": "ja"
  of "kr": "ko"
  of "cn", "hk": "zh-CN"
  of "tw": "zh-TW"
  of "ru": "ru"
  of "nl": "nl-NL"
  of "pl": "pl"
  of "tr": "tr"
  of "se": "sv"
  of "dk": "da"
  of "no": "no"
  of "fi": "fi"
  of "cz": "cs"
  of "ua": "uk"
  of "id": "id"
  of "vn": "vi"
  of "th": "th"
  of "il": "he"
  of "sa", "eg": "ar-SA"
  of "gr": "el"
  of "hu": "hu"
  of "ro": "ro"
  of "bg": "bg"
  of "hr": "hr"
  of "sk": "sk"
  of "my": "ms"
  of "ph", "ng": "en-US"
  else: "en-US"

proc parseLocaleBusca*(paisRaw, idiomaRaw: string):
    (bool, LocaleBusca, string) =
  ## (ok, locale, erro). Sem parametros: br/pt-BR, explicito=false (o
  ## comportamento historico da busca). So pais: idioma padrao do pais.
  ## So idioma: pais sai do sufixo do idioma (pt-BR -> br) ou "br".
  var pais = paisRaw.strip().toLowerAscii()
  var idioma = idiomaRaw.strip()
  if pais.len == 0 and idioma.len == 0:
    return (true, LocaleBusca(pais: "br", idioma: "pt-BR",
                              explicito: false), "")
  if pais.len > 0:
    if pais.len != 2 or pais notin PaisesValidos:
      return (false, LocaleBusca(),
              "parâmetro 'pais' inválido: use 2 letras, ex.: br, us, pt")
  if idioma.len > 0:
    let partes = idioma.split('-')
    if partes.len == 1:
      idioma = partes[0].toLowerAscii()
    elif partes.len == 2:
      idioma = partes[0].toLowerAscii() & "-" & partes[1].toUpperAscii()
    else:
      idioma = ""
    if idioma.len == 0 or idioma notin IdiomasValidos:
      return (false, LocaleBusca(),
              "parâmetro 'idioma' inválido: use ex.: pt-BR, en-US, es")
  if pais.len == 0:
    let partes = idioma.split('-')
    pais = if partes.len == 2: partes[1].toLowerAscii() else: "br"
    if pais notin PaisesValidos:
      pais = "br"
  if idioma.len == 0:
    idioma = idiomaPadraoDoPais(pais)
  (true, LocaleBusca(pais: pais, idioma: idioma, explicito: true), "")

proc bingSearchUrl*(q: string, locale: LocaleBusca): string =
  ## Mercado/idioma explicitos: sem cc/setlang/mkt o Bing devolve
  ## "sem resultados" para IP de datacenter (medido na Oracle).
  let mkt = if '-' in locale.idioma: locale.idioma
            else: locale.idioma & "-" & locale.pais.toUpperAscii()
  "https://www.bing.com/search?q=" & encodeUrl(q) &
    "&cc=" & locale.pais.toUpperAscii() &
    "&setlang=" & locale.idioma & "&mkt=" & mkt

proc truncarUtf8*(s: string, maxCaracteres: int): string =
  ## Corta em no maximo maxCaracteres caracteres sem partir um UTF-8.
  if maxCaracteres <= 0:
    return ""
  var caracteres = 0
  var i = 0
  while i < s.len:
    if (ord(s[i]) and 0xC0) != 0x80: # nao e byte de continuacao
      caracteres += 1
      if caracteres > maxCaracteres:
        break
    i += 1
  s[0 ..< i]

const
  MaxTextoPesquisa* = 4000   # caracteres de texto por resultado
  MaxBytesPesquisa* = 20000  # teto da resposta JSON inteira

proc contarCaracteres(s: string): int =
  for c in s:
    if (ord(c) and 0xC0) != 0x80:
      result += 1

proc pesquisaToJson*(consulta: string, locale: LocaleBusca,
                     resultados: seq[ResultadoPesquisa],
                     limiteBytes: int = MaxBytesPesquisa): JsonNode =
  ## JSON do /pesquisa com teto duro de bytes reais do JSON serializado.
  ## Todos os campos textuais encolhem (consulta, titulo, trecho, erro,
  ## status e texto), respeitando UTF-8 e medindo o escape JSON a cada
  ## tentativa. URL nunca e truncada: URL longa demais omite o resultado.
  ## Truncamentos e omissoes sao declarados; bytes_resposta e exato.
  if limiteBytes < 400:
    result = %*{"erro": "limite_bytes_insuficiente",
                "limite_bytes": limiteBytes, "bytes_resposta": 0}
    var tamanho = ($result).len
    for _ in 0 .. 2:
      result["bytes_resposta"] = %tamanho
      let novo = ($result).len
      if novo == tamanho: break
      tamanho = novo
    result["bytes_resposta"] = %tamanho
    return

  type Entrada = object
    titulo, url, trecho, status, texto, erro: string
    bytesPagina: int
    camposTruncados: seq[string]

  proc marcar(e: var Entrada, campo: string) =
    if campo notin e.camposTruncados:
      e.camposTruncados.add(campo)

  proc limitar(e: var Entrada, campo: string, valor: var string,
               maxCaracteres: int) =
    if contarCaracteres(valor) > maxCaracteres:
      valor = truncarUtf8(valor, maxCaracteres)
      e.marcar(campo)

  var consultaLimitada = consulta
  var consultaTruncada = false
  if contarCaracteres(consultaLimitada) > 512:
    consultaLimitada = truncarUtf8(consultaLimitada, 512)
    consultaTruncada = true

  var entradas: seq[Entrada] = @[]
  var omitidos = 0
  for r in resultados:
    if r.item.url.len > 2048:
      omitidos += 1
      continue
    var e = Entrada(titulo: r.item.title, url: r.item.url,
                    trecho: r.item.snippet, status: r.status,
                    texto: r.texto, erro: r.erro,
                    bytesPagina: r.bytesPagina)
    e.limitar("titulo", e.titulo, 512)
    e.limitar("trecho", e.trecho, 1024)
    e.limitar("status", e.status, 32)
    e.limitar("texto", e.texto, MaxTextoPesquisa)
    e.limitar("erro", e.erro, 512)
    entradas.add(e)

  proc montar(): JsonNode =
    var truncado = consultaTruncada or omitidos > 0
    for e in entradas:
      if e.camposTruncados.len > 0:
        truncado = true
    result = %*{
      "consulta": consultaLimitada,
      "pais": locale.pais,
      "idioma": locale.idioma,
      "total_resultados": entradas.len,
      "total_original": resultados.len,
      "resultados_omitidos": omitidos,
      "truncado": truncado,
      "limite_bytes": limiteBytes,
      "bytes_resposta": 0,
      "resultados": newJArray()
    }
    if consultaTruncada:
      result["consulta_truncada"] = %true
    for e in entradas:
      var entrada = %*{
        "titulo": e.titulo,
        "url": e.url,
        "trecho": e.trecho,
        "status": e.status,
        "texto": e.texto,
        "bytes_pagina": e.bytesPagina
      }
      if e.erro.len > 0:
        entrada["erro"] = %e.erro
      if e.camposTruncados.len > 0:
        entrada["truncado"] = %true
        entrada["campos_truncados"] = %e.camposTruncados
      result["resultados"].add(entrada)
    var tamanho = ($result).len
    for _ in 0 .. 2:
      result["bytes_resposta"] = %tamanho
      let novo = ($result).len
      if novo == tamanho:
        break
      tamanho = novo
    result["bytes_resposta"] = %tamanho

  while true:
    result = montar()
    let tamanho = ($result).len
    if tamanho <= limiteBytes:
      return
    let excesso = tamanho - limiteBytes
    # Acha o campo encolhivel com maior custo real escapado em JSON.
    var melhorEntrada = -2 # -2 nenhum, -1 consulta
    var melhorCampo = ""
    var melhorCusto = 0
    proc considerar(idx: int, campo, valor: string) =
      if valor.len > 0:
        let custo = ($(%valor)).len
        if custo > melhorCusto:
          melhorCusto = custo
          melhorEntrada = idx
          melhorCampo = campo
    considerar(-1, "consulta", consultaLimitada)
    for i, e in entradas:
      considerar(i, "texto", e.texto)
      considerar(i, "trecho", e.trecho)
      considerar(i, "titulo", e.titulo)
      considerar(i, "erro", e.erro)
      considerar(i, "status", e.status)
    if melhorEntrada == -2:
      if entradas.len > 0:
        entradas.setLen(entradas.len - 1)
        omitidos += 1
        continue
      return # cabecalho minimo ja tratado pelo orcamento minimo
    # Remove caracteres suficientes para o excesso, com progresso minimo.
    # Escape/Unicode podem custar mais de 1 byte por caractere; o laco
    # remede o JSON real e repete se ainda passar.
    proc encolher(valor: var string) =
      let caracteres = contarCaracteres(valor)
      let remover = min(caracteres, max(1, excesso div 2 + 1))
      valor = truncarUtf8(valor, caracteres - remover)
    if melhorEntrada == -1:
      encolher(consultaLimitada)
      consultaTruncada = true
    else:
      var e = entradas[melhorEntrada]
      case melhorCampo
      of "texto": encolher(e.texto)
      of "trecho": encolher(e.trecho)
      of "titulo": encolher(e.titulo)
      of "erro": encolher(e.erro)
      else: encolher(e.status)
      e.marcar(melhorCampo)
      entradas[melhorEntrada] = e

const PocketBuscaHtml* = """<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FloppyURL PocketWeb — buscar e navegar leve</title>
<style>
*{box-sizing:border-box}body{margin:0;font-family:system-ui,sans-serif;background:#0f1419;color:#e6edf3;line-height:1.5}
main{max-width:760px;margin:0 auto;padding:16px 14px 40px}
h1{font-size:1.35rem;margin:.3em 0}.selo{display:inline-block;background:#1c2b1a;color:#7ee787;border:1px solid #2ea043;border-radius:999px;padding:2px 10px;font-size:.8rem}
form{display:flex;flex-wrap:wrap;gap:8px;margin:14px 0}input{flex:1;min-width:0;padding:12px;border-radius:8px;border:1px solid #2a3441;background:#161c24;color:#e6edf3;font-size:1rem}
select{padding:12px 8px;border-radius:8px;border:1px solid #2a3441;background:#161c24;color:#e6edf3;font-size:.95rem}
label.completa{display:flex;align-items:center;gap:6px;color:#c9d4e0;font-size:.92rem}
label.completa input{flex:none;width:18px;height:18px}
.texto{color:#c9d4e0;margin-top:8px;white-space:pre-wrap;overflow-wrap:anywhere;font-size:.94rem;max-height:16em;overflow:auto}
button{padding:12px 16px;border:0;border-radius:8px;background:#2ea043;color:#fff;font-size:1rem;font-weight:700;cursor:pointer}
button.sec{background:#212b36;color:#e6edf3;border:1px solid #2a3441}
.card{background:#161c24;border:1px solid #2a3441;border-radius:12px;padding:14px;margin:12px 0}
.card a{color:#58a6ff;font-size:1.05rem;font-weight:700;text-decoration:none;overflow-wrap:anywhere}
.url{color:#7ee787;font-size:.82rem;overflow-wrap:anywhere}.snip{color:#c9d4e0;margin-top:6px}
#stats{color:#9fb0c1;font-size:.9rem;min-height:1.4em}
#viewer{display:none}iframe{width:100%;height:70vh;border:1px solid #2a3441;border-radius:8px;background:#fff}
.row{display:flex;gap:8px;align-items:center;margin:10px 0}.row .atual{flex:1;min-width:0;overflow-wrap:anywhere;color:#9fb0c1;font-size:.88rem}
footer{color:#9fb0c1;font-size:.85rem;margin-top:28px}
</style>
</head>
<body>
<main>
<span class="selo">PocketWeb · Nim 2.4.4 · busca e leitura leves</span>
<h1>Buscar e navegar com economia</h1>
<p>Digite o que procura ou o endereço de um site. A busca volta mini, você
clica e a página abre miniaturizada aqui dentro. Link dentro da página
continua navegando leve, sempre pelo Floppy.</p>
<form id="f">
<input id="q" type="search" autocomplete="off" placeholder="Ex.: notícias hoje, linguagem nim, g1.globo.com">
<select id="pais" title="País da busca" aria-label="País da busca">
<option value="br" selected>Brasil</option><option value="us">EUA</option>
<option value="pt">Portugal</option><option value="es">Espanha</option>
<option value="mx">México</option><option value="ar">Argentina</option>
<option value="gb">Reino Unido</option><option value="fr">França</option>
<option value="de">Alemanha</option><option value="it">Itália</option>
</select>
<select id="idioma" title="Idioma da busca" aria-label="Idioma da busca">
<option value="pt-BR" selected>Português (BR)</option>
<option value="en-US">English (US)</option>
<option value="pt-PT">Português (PT)</option>
<option value="es-ES">Español</option>
<option value="fr-FR">Français</option>
<option value="de-DE">Deutsch</option>
<option value="it-IT">Italiano</option>
</select>
<label class="completa"><input type="checkbox" id="completa">
Pesquisa completa (já traz o texto das páginas)</label>
<button type="submit">Buscar</button>
</form>
<p id="stats" aria-live="polite"></p>
<section id="results"></section>
<section id="viewer">
<div class="row">
<button type="button" class="sec" id="voltar">← Voltar</button>
<span class="atual" id="atual"></span>
</div>
<iframe id="frame" sandbox="allow-scripts" title="Página miniaturizada"></iframe>
</section>
<footer><a href="/tube">▶ PocketTube: YouTube só por fotos + áudio</a><br>
Busca pelo Bing através do seu Floppy; página lida sem script, anúncio
nem imagem pesada. Site com login ou que só monta com JavaScript pesado pode
não abrir aqui. Quem tem o endereço deste Floppy consegue usar a busca.</footer>
</main>
<script>
var stats=document.getElementById('stats'),results=document.getElementById('results'),
viewer=document.getElementById('viewer'),frame=document.getElementById('frame'),
atual=document.getElementById('atual'),pilha=[],atualUrl='';
function fmt(n){if(n<1024)return n+' B';if(n<1048576)return (n/1024).toFixed(1)+' KB';return (n/1048576).toFixed(2)+' MB';}
function ehUrl(t){return /^https?:\/\//i.test(t)||(!/\s/.test(t)&&t.indexOf('.')>0);}
async function buscar(q){
  var pais=document.getElementById('pais').value,
      idioma=document.getElementById('idioma').value,
      completa=document.getElementById('completa').checked;
  stats.textContent='Buscando "'+q+'" ('+pais+'/'+idioma+') pelo Floppy...';
  results.innerHTML='';viewer.style.display='none';
  try{
    var rota=completa?'/pesquisa?n=3&':'/search?';
    var r=await fetch(rota+'q='+encodeURIComponent(q)+
      '&pais='+encodeURIComponent(pais)+'&idioma='+encodeURIComponent(idioma));
    var txt=await r.text();
    if(!r.ok)throw new Error(txt.slice(0,160));
    var dados=JSON.parse(txt);
    var items=Array.isArray(dados)?dados:(dados.resultados||[]);
    stats.textContent=items.length+' resultados · '+pais+'/'+idioma+
      ' · chegaram '+fmt(new Blob([txt]).size)+' no seu aparelho';
    if(!items.length){results.innerHTML='<div class="card">Nenhum resultado. Tente outras palavras ou digite o endereço do site.</div>';return;}
    items.forEach(function(it){
      var titulo=it.title||it.titulo||'',trecho=it.snippet||it.trecho||'';
      var card=document.createElement('div');card.className='card';
      var u=document.createElement('div');u.className='url';u.textContent=it.url;
      var a=document.createElement('a');a.href='#';a.textContent=titulo;
      a.onclick=function(e){e.preventDefault();abrir(it.url,true);};
      var s=document.createElement('div');s.className='snip';s.textContent=trecho;
      card.appendChild(u);card.appendChild(a);card.appendChild(s);
      if(it.texto){var t=document.createElement('div');t.className='texto';
        t.textContent=it.texto;card.appendChild(t);}
      else if(it.erro){var er=document.createElement('div');er.className='snip';
        er.textContent='Texto não veio: '+it.erro;card.appendChild(er);}
      results.appendChild(card);
    });
  }catch(e){stats.textContent='Falha na busca: '+e.message;}
}
async function desempacotar(boot){
  var dados=boot.split('#')[1].split(';').slice(5).join(';');
  var b64=dados.replace(/-/g,'+').replace(/_/g,'/');
  while(b64.length%4)b64+='=';
  var bin=atob(b64),bytes=new Uint8Array(bin.length);
  for(var i=0;i<bin.length;i++)bytes[i]=bin.charCodeAt(i);
  var ds=new DecompressionStream('deflate-raw');
  var w=ds.writable.getWriter();w.write(bytes);w.close();
  return await new Response(ds.readable).text();
}
async function abrir(url,empilha){
  if(empilha&&atualUrl)pilha.push(atualUrl);
  atualUrl=url;atual.textContent=url;
  stats.textContent='Miniaturizando '+url+' ...';
  try{
    var r=await fetch('/pack?url='+encodeURIComponent(url));
    var txt=await r.text();
    if(!r.ok)throw new Error(txt.slice(0,200));
    var d=JSON.parse(txt);
    var html=await desempacotar(d.boot_url);
    frame.srcdoc=html;viewer.style.display='block';results.innerHTML='';
    var pct=d.original_bytes>0?Math.round((1-d.compressed_bytes/d.original_bytes)*100):0;
    stats.textContent='Original '+fmt(d.original_bytes)+' → chegou '+fmt(d.compressed_bytes)+' comprimido (-'+pct+'%) · leitura de '+fmt(new Blob([html]).size);
    viewer.scrollIntoView();
  }catch(e){stats.textContent='Não abriu: '+e.message;}
}
document.getElementById('voltar').onclick=function(){
  var ant=pilha.pop();
  if(ant)abrir(ant,false);
  else{viewer.style.display='none';atualUrl='';stats.textContent='';}
};
window.addEventListener('message',function(e){
  if(e.source!==frame.contentWindow)return;
  if(e.data&&e.data.type==='POCKET_NAV'&&/^https?:\/\//i.test(e.data.url))abrir(e.data.url,true);
});
document.getElementById('f').onsubmit=function(e){
  e.preventDefault();
  var t=document.getElementById('q').value.trim();if(!t)return;
  pilha=[];atualUrl='';
  if(ehUrl(t))abrir(/^https?:\/\//i.test(t)?t:'https://'+t,false);
  else buscar(t);
};
var params=new URLSearchParams(location.search);
if(params.get('q')){document.getElementById('q').value=params.get('q');buscar(params.get('q'));}
else if(params.get('url'))abrir(params.get('url'),false);
</script>
</body>
</html>
"""
