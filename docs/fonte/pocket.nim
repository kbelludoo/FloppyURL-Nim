# PocketWeb no navegador — FloppyURL-Nim
# Nim puro compilado para JavaScript:
#   nim js -d:release --opt:size -o:../pocket.js pocket.nim
#
# Empacota texto/HTML no formato do PocketWeb V2 do projeto:
#   web: v2;deflate;[1/1];<sha256 texto>;<base64url deflate cru>
#   nativo: v2;deflate;[1/1];<sha256 codificado>;<sha256 chunk>;<dados>
# e coloca tudo no fragmento (#...) do link. Nada sai do aparelho:
# comprimir, gerar o link e desempacotar acontecem no navegador de
# quem usa. Conteudo empacotado nunca roda script nesta pagina:
# HTML abre em iframe sandbox sem scripts; texto abre como texto.
import dom, asyncjs, jsffi, strutils

# ---------- ligacoes com APIs do navegador (interop) ----------
proc temCompression(): bool {.
  importjs: "(typeof CompressionStream !== 'undefined' && typeof DecompressionStream !== 'undefined')".}
proc deflateBuf(t: cstring): Future[JsObject] {.
  importjs: "new Response(new Blob([#]).stream().pipeThrough(new CompressionStream('deflate-raw'))).arrayBuffer()".}
proc inflateTexto(u: JsObject): Future[cstring] {.
  importjs: "new Response(new Blob([#]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).text()".}
proc bytesDe(buf: JsObject): seq[int] {.
  importjs: "Array.from(new Uint8Array(#))".}
proc u8(a: seq[int]): JsObject {.importjs: "new Uint8Array(#)".}
proc sha256Hex(t: cstring): Future[cstring] {.
  importjs: "(async function(x){var h=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(x));return Array.from(new Uint8Array(h)).map(function(b){return b.toString(16).padStart(2,'0')}).join('')})(#)".}
proc utf8Len(t: cstring): int {.
  importjs: "new TextEncoder().encode(#).length".}
proc buscarTexto(url: cstring): Future[cstring] {.
  importjs: "fetch(#).then(function(r){if(!r.ok)throw new Error('HTTP '+r.status);return r.text()})".}
proc copiarTexto(t: cstring): Future[JsObject] {.
  importjs: "navigator.clipboard.writeText(#)".}
proc hrefSemHash(): cstring {.importjs: "location.href.split(String.fromCharCode(35))[0]".}
proc hashAtual(): cstring {.importjs: "(location['hash'])".}
proc decodificarUri(t: cstring): cstring {.importjs: "decodeURIComponent(#)".}
proc temDom(): bool {.
  importjs: "(typeof document !== 'undefined' && !!document.getElementById('ferramenta'))".}
proc aoMudarHash(cb: proc()) {.
  importjs: "window.addEventListener('hashchange', #)".}
proc definirSrcdoc(el: Element, html: cstring) {.importjs: "#.srcdoc = #".}
proc definirDisplay(el: Element, v: cstring) {.importjs: "#.style.display = #".}
proc rolarAte(el: Element) {.importjs: "#.scrollIntoView({behavior:'smooth'})".}
proc selecionar(el: Element) {.importjs: "#.select()".}

# ---------- base64url (puro, sem padding) ----------
const alfabeto = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

proc b64urlCodificar(bytes: seq[int]): string =
  var i = 0
  while i + 3 <= bytes.len:
    let n = (bytes[i] shl 16) or (bytes[i + 1] shl 8) or bytes[i + 2]
    result.add alfabeto[(n shr 18) and 63]
    result.add alfabeto[(n shr 12) and 63]
    result.add alfabeto[(n shr 6) and 63]
    result.add alfabeto[n and 63]
    i += 3
  let resto = bytes.len - i
  if resto == 1:
    let n = bytes[i] shl 16
    result.add alfabeto[(n shr 18) and 63]
    result.add alfabeto[(n shr 12) and 63]
  elif resto == 2:
    let n = (bytes[i] shl 16) or (bytes[i + 1] shl 8)
    result.add alfabeto[(n shr 18) and 63]
    result.add alfabeto[(n shr 12) and 63]
    result.add alfabeto[(n shr 6) and 63]

proc b64urlDecodificar(s: string): seq[int] =
  var acc = 0
  var bits = 0
  for c in s:
    let v = alfabeto.find(c)
    if v < 0: continue
    acc = (acc shl 6) or v
    bits += 6
    if bits >= 8:
      bits -= 8
      result.add (acc shr bits) and 255

# ---------- formato PocketWeb V2 ----------
proc montarPayload(hash, dados: string): string =
  "v2;deflate;[1/1];" & hash & ";" & dados

proc hashValido(s: string): bool =
  s.len == 64 and s.allCharsInSet({'0'..'9', 'a'..'f'})

proc separarPayload(payload: string): tuple[hash, dados: string,
                                            hashCodificado, ok: bool] =
  var p = payload.strip()
  if p.startsWith("#"): p = p[1 .. ^1]
  try: p = $decodificarUri(p.cstring)
  except CatchableError: return ("", "", false, false)
  let partes = p.split(';')
  if partes.len notin [5, 6] or partes[0] != "v2" or
      partes[1] != "deflate" or partes[2] != "[1/1]" or
      not hashValido(partes[3]):
    return ("", "", false, false)
  let nativo = partes.len == 6
  # Formato do packager nativo: hash total e hash do chunk [1/1]
  # são iguais, ambos SHA-256 da string base64url. O formato web
  # existente possui um único SHA-256 do conteúdo descomprimido.
  if nativo and partes[3] != partes[4]:
    return ("", "", false, false)
  let dados = partes[^1]
  if dados.len == 0 or not dados.allCharsInSet(
      {'A'..'Z', 'a'..'z', '0'..'9', '-', '_'}):
    return ("", "", false, false)
  (partes[3], dados, nativo, true)

proc empacotarTexto(conteudo: string): Future[string] {.async.} =
  let buf = await deflateBuf(conteudo.cstring)
  let bytes = bytesDe(buf)
  let hash = $await sha256Hex(conteudo.cstring)
  return montarPayload(hash, b64urlCodificar(bytes))

proc desempacotarPayload(payload: string): Future[string] {.async.} =
  let (hash, dados, hashCodificado, ok) = separarPayload(payload)
  if not ok:
    raise newException(ValueError, "link pocket não reconhecido")
  let bytes = b64urlDecodificar(dados)
  if b64urlCodificar(bytes) != dados:
    raise newException(ValueError, "base64url inválido")
  if hashCodificado:
    let conferido = $await sha256Hex(dados.cstring)
    if conferido != hash:
      raise newException(ValueError,
        "hash não confere: o link chegou cortado ou alterado")
  let texto = $await inflateTexto(u8(bytes))
  if not hashCodificado:
    let conferido = $await sha256Hex(texto.cstring)
    if conferido != hash:
      raise newException(ValueError,
        "hash não confere: o link chegou cortado ou alterado")
  return texto

# Exportado para o teste de ida e volta fora do navegador.
proc pocketPack*(t: cstring): Future[cstring] {.exportc, async.} =
  return (await empacotarTexto($t)).cstring

proc pocketUnpack*(p: cstring): Future[cstring] {.exportc, async.} =
  return (await desempacotarPayload($p)).cstring

# ---------- calculadora de miniaturizacao (secao secundaria) ----------
proc miniaturizar*(entrada: string): string =
  var ultimoEspaco = false
  for c in entrada:
    if c in {' ', '\t', '\n', '\r'}:
      if not ultimoEspaco: result.add ' '
      ultimoEspaco = true
    else:
      result.add c
      ultimoEspaco = false
  result = result.strip()

# ---------- pagina ----------
proc esc(s: string): string =
  s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
   .replace("\"", "&quot;")

proc fmtBytes(n: int): string =
  if n < 1024: return $n & " bytes"
  let kb = n.float / 1024.0
  if kb < 1024: return formatFloat(kb, ffDecimal, 1).replace(".", ",") & " KB"
  formatFloat(kb / 1024.0, ffDecimal, 2).replace(".", ",") & " MB"

proc linha(rotulo, valor: string): string =
  "<div class=\"linha\"><span>" & esc(rotulo) & "</span><strong>" &
    esc(valor) & "</strong></div>"

proc el(id: string): Element = document.getElementById(id.cstring)

proc pareceHtml(s: string): bool =
  let t = s.strip().toLowerAscii()
  t.startsWith("<!doctype") or t.startsWith("<html") or
    ("<" in t and ">" in t and ("<p" in t or "<div" in t or "<h1" in t or
     "<h2" in t or "<body" in t or "<br" in t or "<a " in t))

proc mostrarLeitura(conteudo: string) =
  let secao = el("leitura")
  definirDisplay(secao, "block".cstring)
  let quadro = el("quadro")
  let texto = el("leitura-texto")
  if pareceHtml(conteudo):
    definirDisplay(quadro, "block".cstring)
    definirDisplay(texto, "none".cstring)
    definirSrcdoc(quadro, conteudo.cstring)
    el("leitura-nota").textContent =
      "HTML desempacotado em quadro isolado (sandbox, sem scripts).".cstring
  else:
    definirDisplay(quadro, "none".cstring)
    definirDisplay(texto, "block".cstring)
    texto.textContent = conteudo.cstring
    el("leitura-nota").textContent =
      "Texto desempacotado do link, sem sair do seu aparelho.".cstring
  el("leitura-bruto").textContent = conteudo.cstring

proc abrirDoHash() {.async.} =
  let h = $hashAtual()
  if not h.startsWith("#v2;"): return
  try:
    let conteudo = await desempacotarPayload(h)
    mostrarLeitura(conteudo)
    rolarAte(el("leitura"))
  except CatchableError as e:
    definirDisplay(el("leitura"), "block".cstring)
    el("leitura-nota").textContent =
      ("Não deu para abrir este link pocket: " & e.msg).cstring

proc empacotar() {.async.} =
  let saida = el("resultado")
  let conteudo = $cast[TextAreaElement](el("entrada")).value
  if conteudo.strip().len == 0:
    saida.innerHTML =
      "<p class=\"erro\">Cole um texto ou HTML primeiro.</p>".cstring
    return
  if not temCompression():
    saida.innerHTML = ("<p class=\"erro\">Este navegador não tem " &
      "CompressionStream, então não consigo comprimir aqui. " &
      "Tente um navegador atual.</p>").cstring
    return
  let antes = utf8Len(conteudo.cstring)
  if antes > 1_000_000:
    saida.innerHTML = ("<p class=\"erro\">Conteúdo grande demais para " &
      "um link (limite de 1 MB, igual ao packager do projeto). " &
      "Cole uma parte menor.</p>").cstring
    return
  try:
    let payload = await empacotarTexto(conteudo)
    let link = $hrefSemHash() & "#" & payload
    let dados = separarPayload(payload).dados
    let comprimido = b64urlDecodificar(dados).len
    let economia = (1.0 - link.len.float / max(antes, 1).float) * 100.0
    cast[TextAreaElement](el("link-pocket")).value = link.cstring
    definirDisplay(el("caixa-link"), "block".cstring)
    var html = linha("Conteúdo original", fmtBytes(antes)) &
      linha("Comprimido (deflate)", fmtBytes(comprimido)) &
      linha("Link pocket inteiro", fmtBytes(link.len))
    if economia > 0:
      html &= linha("Economia contra o original",
                    formatFloat(economia, ffDecimal, 1).replace(".", ",") & "%")
    else:
      html &= "<p class=\"nota\">Texto pequeno: o link fica maior que o " &
        "original. PocketWeb compensa em página/texto maior e repetitivo.</p>"
    html &= "<p class=\"ok\">Pronto: quem abrir esse link vê o conteúdo " &
      "desempacotado na hora, sem servidor no meio.</p>"
    saida.innerHTML = html.cstring
    mostrarLeitura(conteudo)
  except CatchableError as e:
    saida.innerHTML =
      ("<p class=\"erro\">Falhou ao empacotar: " & esc(e.msg) & "</p>").cstring

proc buscarUrl() {.async.} =
  let saida = el("resultado")
  let url = ($cast[InputElement](el("url")).value).strip()
  if not (url.startsWith("http://") or url.startsWith("https://")):
    saida.innerHTML =
      "<p class=\"erro\">Escreva uma URL começando com https://</p>".cstring
    return
  saida.innerHTML = "<p>Buscando a página...</p>".cstring
  try:
    let texto = $await buscarTexto(url.cstring)
    cast[TextAreaElement](el("entrada")).value = texto.cstring
    saida.innerHTML = ("<p class=\"ok\">Página buscada (" &
      fmtBytes(utf8Len(texto.cstring)) &
      "). Agora toque em Empacotar.</p>").cstring
  except CatchableError:
    saida.innerHTML = ("<p class=\"erro\">O navegador não deixou buscar " &
      "essa URL direto (bloqueio CORS do site de origem, comum). " &
      "Abra a página, copie o texto ou o HTML e cole aqui em cima " &
      "que empacota do mesmo jeito, sem servidor.</p>").cstring

proc copiarLink() {.async.} =
  let campo = cast[TextAreaElement](el("link-pocket"))
  try:
    discard await copiarTexto(campo.value)
    el("resultado").innerHTML =
      "<p class=\"ok\">Link pocket copiado.</p>".cstring
  except CatchableError:
    selecionar(el("link-pocket"))
    el("resultado").innerHTML = ("<p class=\"nota\">Link selecionado: " &
      "copie com Ctrl+C ou segurando o dedo.</p>").cstring

proc calcularMini() =
  let entrada = $cast[TextAreaElement](el("calc-entrada")).value
  let saida = miniaturizar(entrada)
  let antes = utf8Len(entrada.cstring)
  let depois = utf8Len(saida.cstring)
  let economia = if antes > 0:
      (1.0 - depois.float / antes.float) * 100.0 else: 0.0
  el("calc-resultado").innerHTML = (
    linha("Antes", fmtBytes(antes)) &
    linha("Miniaturizado", fmtBytes(depois)) &
    linha("Economia",
          formatFloat(economia, ffDecimal, 1).replace(".", ",") & "%") &
    "<pre>" & esc(saida) & "</pre>").cstring

proc montar() =
  el("empacotar").addEventListener("click",
    proc(e: Event) = discard empacotar())
  el("buscar").addEventListener("click",
    proc(e: Event) = discard buscarUrl())
  el("copiar").addEventListener("click",
    proc(e: Event) = discard copiarLink())
  el("calc-botao").addEventListener("click",
    proc(e: Event) = calcularMini())
  aoMudarHash(proc() = discard abrirDoHash())
  calcularMini()
  discard abrirDoHash()

when isMainModule:
  if temDom():
    montar()
