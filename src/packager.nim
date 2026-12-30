## PocketWeb HTML Packager in pure Nim
## Zero external dependencies.

import std/[strutils, base64, json]
import sha256
import deflate
import mini_ia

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

## Injects base href and parent navigation listener into HTML.
proc injectPocketWebScript*(rawHTML, targetURL: string): string =
  let injection = "<base href=\"" & targetURL & "\"><script>document.addEventListener('click',function(e){var a=e.target.closest('a');if(a&&a.href&&!a.href.startsWith('javascript:')&&!a.href.startsWith('#')){e.preventDefault();window.parent.postMessage({type:'POCKET_NAV',url:a.href},'*');}});</script>"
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

proc packHTML*(rawHTML, targetURL: string): PackResponse =
  let origBytes = rawHTML.len
  let injected = injectPocketWebScript(rawHTML, targetURL)
  # Mini IA especialista do FloppyURL: nivel 0 (pagina pequena)
  # pula a minificacao; nivel >= 1 mantem o comportamento atual.
  var ia = carregarMiniIaFloppy()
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

  # Aprendizado ligado no loop: o sinal real e quanto a
  # miniaturizacao encolheu a pagina neste pack (o deflate aqui
  # e stored, entao reduction_pct nao mede o nivel). Grava no
  # mini_ia.log sem nunca derrubar o pack se o log falhar.
  let reducaoMini = if injected.len > 0:
      float64(injected.len - minified.len) / float64(injected.len) * 100.0
    else: 0.0
  var medidasResultado = medidas
  medidasResultado.reducaoAnteriorPct = reducaoMini
  ia.aprender(medidasResultado, saida = 0, funcionou = reducaoMini > 0.0)

  let bootURL = "https://kbelludoo.github.io/FloppyURL/#v2;" & algo & ";[1/1];" & chunkSHA & ";" & chunkSHA & ";" & encoded

  return PackResponse(
    status: "success",
    engine: "Nim 2.2+ (PocketWeb Pure Engine)",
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
