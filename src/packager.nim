## PocketWeb HTML Packager in pure Nim
## Zero external dependencies.

import std/[strutils, base64, json]
import sha256
import deflate
import mini_ia
when not defined(js):
  import std/[monotimes, times]
  import pack_observer

type
  PackResponse* = object
    status*: string
    engine*: string
    algorithm*: string
    original_url*: string
    original_bytes*: int
    compressed_bytes*: int
    encoded_chars*: int
    reduction_pct*: float64
    sha256*: string
    boot_url*: string
    nivel_mini_ia*: int
    timeout_socks_ms*: int

proc escapeAttr*(s: string): string =
  ## Escapa valor refletido em atributo HTML (href).
  result = newStringOfCap(s.len)
  for c in s:
    case c
    of '&': result.add("&amp;")
    of '<': result.add("&lt;")
    of '>': result.add("&gt;")
    of '"': result.add("&quot;")
    of '\'': result.add("&#39;")
    else: result.add(c)

const ReaderStyle* = "<style>body{font-family:system-ui,sans-serif;line-height:1.55;margin:0 auto;padding:16px;max-width:760px;color:#17202a;background:#fff;overflow-wrap:break-word}img,video,iframe{max-width:100%}a{color:#0b57d0}table{border-collapse:collapse;max-width:100%}td,th{border:1px solid #ccc;padding:6px}pre{overflow-x:auto}</style>"

## Injects base href, reader style and parent navigation listener into HTML.
proc injectPocketWebScript*(rawHTML, targetURL: string): string =
  let injection = "<base href=\"" & escapeAttr(targetURL) & "\">" & ReaderStyle & "<script>document.addEventListener('click',function(e){var a=e.target.closest('a');if(a&&a.href&&!a.href.startsWith('javascript:')&&!a.href.startsWith('#')){e.preventDefault();window.parent.postMessage({type:'POCKET_NAV',url:a.href},'*');}});</script>"
  let lower = rawHTML.toLowerAscii()
  let headPos = lower.find("<head>")
  if headPos != -1:
    return rawHTML[0 .. headPos + 5] & injection & rawHTML[headPos + 6 .. ^1]
  else:
    return injection & rawHTML

## Fast HTML Minifier: removes HTML comments, collapses spaces between tags.
proc minifyHTML*(input: string): string =
  result = newStringOfCap(input.len)
  var i = 0
  let n = input.len

  while i < n:
    # Remove HTML comments: <!-- ... -->
    if i + 3 < n and input[i] == '<' and input[i+1] == '!' and input[i+2] == '-' and input[i+3] == '-':
      i += 4
      while i + 2 < n and not (input[i] == '-' and input[i+1] == '-' and input[i+2] == '>'):
        i += 1
      i += 3
      continue

    # Collapse consecutive spaces outside tags
    if input[i] in {' ', '\t', '\r', '\n'}:
      if result.len > 0 and result[^1] != ' ' and result[^1] != '>':
        result.add(' ')
      i += 1
      while i < n and input[i] in {' ', '\t', '\r', '\n'}:
        i += 1
      if i < n and input[i] == '<' and result.len > 0 and result[^1] == ' ':
        result.setLen(result.len - 1)
      continue

    result.add(input[i])
    i += 1

const DropWithContent = ["script", "style", "iframe", "object", "noscript",
  "svg", "video", "audio", "canvas", "template", "form", "button", "select",
  "textarea"]
const DropVoid = ["link", "meta", "img", "input", "source", "track", "embed",
  "base", "hr"]

proc attrValue(tag, name: string): string =
  ## Valor de atributo dentro de uma tag ja isolada (com aspas ou sem).
  let lower = tag.toLowerAscii()
  var i = lower.find(name & "=")
  if i < 0: return ""
  i += name.len + 1
  if i < tag.len and tag[i] in {'"', '\''}:
    let q = tag[i]
    let j = tag.find(q, i + 1)
    if j < 0: return tag[i + 1 .. ^1]
    return tag[i + 1 ..< j]
  var j = i
  while j < tag.len and tag[j] notin {' ', '\t', '>', '/'}:
    j += 1
  tag[i ..< j]

proc stripHeavy*(input: string): string =
  ## Leitura leve de verdade: fora script/estilo/iframe/imagem/video e
  ## atributo pesado ou executavel; fica texto, titulo e link navegavel.
  ## E o que faz a economia ser real no celular, nao so no HTML baixado.
  result = newStringOfCap(input.len)
  let lower = input.toLowerAscii()
  var i = 0
  while i < input.len:
    if input[i] != '<':
      result.add(input[i])
      i += 1
      continue
    if lower.continuesWith("<!--", i):
      let j = lower.find("-->", i + 4)
      i = if j < 0: input.len else: j + 3
      continue
    let gt = input.find('>', i)
    if gt < 0:
      break
    let tag = input[i .. gt]
    var name = ""
    var k = i + 1
    let closing = k < input.len and input[k] == '/'
    if closing: k += 1
    while k < input.len and input[k] in {'a'..'z', 'A'..'Z', '0'..'9'}:
      name.add(input[k].toLowerAscii())
      k += 1
    if name.len == 0:
      i = gt + 1
      continue
    if name in DropWithContent:
      if closing:
        i = gt + 1
        continue
      # pula ate o fechamento correspondente (sem aninhamento perfeito:
      # suficiente para script/style/iframe, que nao aninham no mesmo nome)
      let closeTag = "</" & name
      let j = lower.find(closeTag, gt)
      if j < 0:
        i = gt + 1
      else:
        let closeGt = input.find('>', j)
        i = if closeGt < 0: input.len else: closeGt + 1
      continue
    if name in DropVoid:
      if name == "img":
        let alt = attrValue(tag, "alt").strip()
        if alt.len > 0:
          result.add(" [imagem: " & escapeAttr(alt) & "] ")
      i = gt + 1
      continue
    if closing:
      result.add("</" & name & ">")
      i = gt + 1
      continue
    # Tag que fica: so href seguro em <a> e colspan/rowspan em tabela.
    result.add("<" & name)
    if name == "a":
      let href = attrValue(tag, "href").strip()
      let lh = href.toLowerAscii()
      if href.len > 0 and not lh.startsWith("javascript:") and
         not lh.startsWith("data:") and not lh.startsWith("vbscript:"):
        result.add(" href=\"" & escapeAttr(href) & "\"")
    if name in ["td", "th"]:
      for a in ["colspan", "rowspan"]:
        let v = attrValue(tag, a)
        if v.len > 0 and v.allCharsInSet({'0'..'9'}):
          result.add(" " & a & "=\"" & v & "\"")
    result.add(">")
    i = gt + 1

proc packHTML*(rawHTML, targetURL: string): PackResponse =
  when not defined(js):
    let started = getMonoTime()
  let origBytes = rawHTML.len
  let stripped = stripHeavy(rawHTML)
  let injected = injectPocketWebScript(stripped, targetURL)
  # Mini IA especialista do FloppyURL: nivel 0 (pagina pequena)
  # pula a minificacao; nivel >= 1 mantem o comportamento atual.
  # Do not load weights trained on unverified, post-action labels.
  let ia = novaMiniIaFloppy()
  let medidas = MedidasFloppy(tamanhoPaginaBytes: origBytes)
  let ajuste = ia.ajustar(medidas)
  let minified = if ajuste.nivelMiniaturizacao == 0: injected
                 else: minifyHTML(injected)

  let comp = compressDeflate(minified)
  let compBytes = comp.len

  # Base64 Raw URL Encoding (no padding, url-safe: - and _)
  var encoded = encode(cast[string](comp), safe = true)
  encoded = encoded.replace("=", "") # Strip padding

  let chunkSHA = computeSHA256(encoded)
  let algo = "deflate"

  let reduction = if origBytes > 0 and origBytes >= compBytes:
    float64(origBytes - compBytes) / float64(origBytes) * 100.0
  else:
    0.0

  # Measure packing; smaller bytes alone do not prove the page retained quality.
  # The timeout is only a suggestion in the response, not applied here.
  when not defined(js):
    observePack(origBytes, stripped.len, injected.len, minified.len,
                compBytes, encoded.len, ajuste.nivelMiniaturizacao,
                ajuste.timeoutSocksMs, ajuste.nivelMiniaturizacao != 0,
                (getMonoTime() - started).inMicroseconds)

  let bootURL = "https://kbelludoo.github.io/FloppyURL-Nim/#v2;" & algo & ";[1/1];" & chunkSHA & ";" & chunkSHA & ";" & encoded

  return PackResponse(
    status: "success",
    engine: "Nim 2.4.4 (PocketWeb Pure Engine)",
    algorithm: algo,
    original_url: targetURL,
    original_bytes: origBytes,
    compressed_bytes: compBytes,
    encoded_chars: encoded.len,
    reduction_pct: reduction,
    sha256: chunkSHA,
    boot_url: bootURL,
    nivel_mini_ia: ajuste.nivelMiniaturizacao,
    timeout_socks_ms: ajuste.timeoutSocksMs
  )

proc toJson*(res: PackResponse): JsonNode =
  %*{
    "status": res.status,
    "engine": res.engine,
    "algorithm": res.algorithm,
    "original_url": res.original_url,
    "original_bytes": res.original_bytes,
    "compressed_bytes": res.compressed_bytes,
    "encoded_chars": res.encoded_chars,
    "reduction_pct": res.reduction_pct,
    "sha256": res.sha256,
    "boot_url": res.boot_url,
    "nivel_mini_ia": res.nivel_mini_ia,
    "timeout_socks_ms": res.timeout_socks_ms
  }
