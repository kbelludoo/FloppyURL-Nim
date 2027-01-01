## FloppyURL Core HTTP Server in pure Nim 2.4.4
## Implements P0 (strict validation, 413 limits, semantic codes, graceful shutdown),
## P1 (security headers, low latency), and P2 (healthchecks, structured logs).
##
## Hardening (2026-12-30, sem mudar o uso publico legitimo):
## - /mini,/proxy,/search: so http/https publico (SSRF bloqueado: localhost,
##   IP privado/reservado/link-local/metadata, host interno/sem ponto,
##   credencial na URL, porta fora da lista), DNS conferido antes de buscar,
##   redirect seguido a mao (max 5) revalidando cada salto, timeout total e
##   teto de bytes da resposta, HTML refletido escapado, log sem query/segredo.
## - Arquivo estatico confinado dentro do webDir (sem ../, sem dotfile,
##   so extensoes web, teto de tamanho, symlink nao escapa).
## - CORS desligado por padrao; so a origem exata configurada, se houver.
## - Escuta padrao 127.0.0.1 (tunel local continua funcionando); -bind: muda.
## - /v1/simulate-error desligado por padrao (so com ligacao explicita).
## - Limite simples: concorrencia do /mini e teto por minuto (429).
## - /health com uptime_seconds de verdade (relogio monotonico).

import std/[asynchttpserver, asyncdispatch, asyncnet, json, strutils, times,
            os, uri, httpclient, net, nativesockets, monotimes]
import packager
import buscador
import pockettube
import tubeauth
import router

const
  MaxBodyBytes* = 1024 * 1024 # 1 MB maximum payload limit (P0.3)
  MaxMiniBytes* = 2 * 1024 * 1024 # teto da pagina buscada pelo /mini
  MiniTimeoutMs* = 10_000 # timeout total da busca do /mini
  MaxMiniRedirects* = 5
  MaxMiniConcurrent* = 4
  MaxMiniPerMinute* = 60
  MaxStaticBytes* = 10 * 1024 * 1024
  MaxUrlLen* = 2048
  ServerHeader* = "FloppyURL-Nim/2.4.4"

type
  ServerConfig* = object
    port*: int
    webDir*: string
    enableRouter*: bool
    bindAddr*: string        # "" = 127.0.0.1
    corsOrigin*: string      # "" = sem CORS; senao origem exata permitida
    enableSimulateError*: bool

  FloppyServer* = ref object
    config*: ServerConfig
    httpServer*: AsyncHttpServer
    router*: Router
    isRunning*: bool
    startedAt*: MonoTime
    activeMini*: int
    activeAudio*: int
    miniWindowStart*: int64
    miniWindowCount*: int

proc newFloppyServer*(config: ServerConfig): FloppyServer =
  FloppyServer(
    config: config,
    httpServer: newAsyncHttpServer(maxBody = MaxBodyBytes),
    router: newRouter(),
    isRunning: false,
    startedAt: getMonoTime()
  )

proc logJson(level, msg: string, fields: openArray[(string, string)] = []) =
  var obj = %*{
    "timestamp": $now(),
    "level": level,
    "message": msg
  }
  for (k, v) in fields:
    obj[k] = %v
  echo $obj

proc escapeHtml*(s: string): string =
  ## Escapa texto refletido em HTML/atributo.
  result = newStringOfCap(s.len)
  for c in s:
    case c
    of '&': result.add("&amp;")
    of '<': result.add("&lt;")
    of '>': result.add("&gt;")
    of '"': result.add("&quot;")
    of '\'': result.add("&#39;")
    else: result.add(c)

proc sanitizeRequestId*(raw: string): string =
  ## X-Request-ID do cliente so entra se for curto e seguro (log/header).
  if raw.len == 0 or raw.len > 64:
    return ""
  for c in raw:
    if c notin {'A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'}:
      return ""
  raw

# ---------------------------------------------------------------- SSRF guard

proc isPublicIpv4*(a, b, c, d: int): bool =
  ## false para privado, reservado, loopback, link-local, metadata, etc.
  if a == 0: return false                 # 0.0.0.0/8 "this host"
  if a == 10: return false                # privado
  if a == 100 and b in 64..127: return false # CGNAT 100.64/10
  if a == 127: return false               # loopback
  if a == 169 and b == 254: return false  # link-local (incl. 169.254.169.254)
  if a == 172 and b in 16..31: return false  # privado
  if a == 192 and b == 0 and c == 0: return false   # 192.0.0.0/24
  if a == 192 and b == 0 and c == 2: return false   # TEST-NET-1
  if a == 192 and b == 88 and c == 99: return false # 6to4 relay (reservado)
  if a == 192 and b == 168: return false  # privado
  if a == 198 and b in 18..19: return false  # benchmarking 198.18/15
  if a == 198 and b == 51 and c == 100: return false # TEST-NET-2
  if a == 203 and b == 0 and c == 113: return false  # TEST-NET-3
  if a >= 224: return false               # multicast + reservado + broadcast
  true

proc isPublicIp*(ip: IpAddress): bool =
  case ip.family
  of IpAddressFamily.IPv4:
    let a = ip.address_v4
    isPublicIpv4(int(a[0]), int(a[1]), int(a[2]), int(a[3]))
  of IpAddressFamily.IPv6:
    let a = ip.address_v6
    # IPv4-mapeado ::ffff:x.x.x.x julga pelo IPv4 embutido
    var mapped = true
    for i in 0..9:
      if a[i] != 0: mapped = false
    if mapped and a[10] == 0xff and a[11] == 0xff:
      return isPublicIpv4(int(a[12]), int(a[13]), int(a[14]), int(a[15]))
    if a == [0'u8,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]: return false # ::
    if a == [0'u8,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]: return false # ::1
    if a[0] == 0xff: return false                    # multicast ff00::/8
    if (a[0] and 0xfe) == 0xfc: return false         # unique-local fc00::/7
    if a[0] == 0xfe and (a[1] and 0xc0) == 0x80: return false # link-local fe80::/10
    if a[0] == 0x20 and a[1] == 0x01 and a[2] == 0x0d and a[3] == 0xb8:
      return false                                   # documentacao 2001:db8::/32
    if a[0] == 0x01 and a[1] == 0x00: return false   # discard 100::/64 (aprox. /16)
    true

proc parseStrictIpv4(host: string): (bool, array[4, int]) =
  ## So "a.b.c.d" decimal canonico; forma estranha (127.1, 0x7f.1, 2130706433)
  ## nao passa como IP e cai na recusa de host numerico.
  let parts = host.split('.')
  if parts.len != 4:
    return (false, [0, 0, 0, 0])
  var nums: array[4, int]
  for i, p in parts:
    if p.len == 0 or p.len > 3:
      return (false, nums)
    if p.len > 1 and p[0] == '0':
      return (false, nums) # zero a esquerda = octal ambiguo
    for ch in p:
      if ch notin {'0'..'9'}:
        return (false, nums)
    nums[i] = parseInt(p)
    if nums[i] > 255:
      return (false, nums)
  (true, nums)

proc validatePublicUrlSyntax*(url: string): (bool, string) =
  ## (ok, motivo). Nao faz DNS; ver checkResolvedHostPublic.
  if url.len == 0 or url.len > MaxUrlLen:
    return (false, "url vazia ou longa demais")
  for ch in url:
    if ch <= ' ' or ch == '\x7f':
      return (false, "url com espaco ou controle")
  var u: Uri
  try:
    u = parseUri(url)
  except CatchableError:
    return (false, "url invalida")
  let scheme = u.scheme.toLowerAscii()
  if scheme != "http" and scheme != "https":
    return (false, "esquema nao permitido")
  if u.username.len > 0 or u.password.len > 0:
    return (false, "credencial na url nao permitida")
  var host = u.hostname.toLowerAscii()
  if host.endsWith("."):
    host = host[0 .. ^2]
  if host.len == 0:
    return (false, "host vazio")
  if u.port.len > 0:
    var portNum: int
    try:
      portNum = parseInt(u.port)
    except CatchableError:
      return (false, "porta invalida")
    if portNum notin [80, 443, 8080, 8443]:
      return (false, "porta nao permitida")
  # IPv6 literal
  if ':' in host or u.isIpv6:
    try:
      let ip = parseIpAddress(host)
      if not isPublicIp(ip):
        return (false, "ip nao publico")
      return (true, "")
    except CatchableError:
      return (false, "ip invalido")
  # Host so de digitos/pontos tem que ser IPv4 canonico publico
  var numericHost = true
  for ch in host:
    if ch notin {'0'..'9', '.'}:
      numericHost = false
      break
  if numericHost:
    let (ok, nums) = parseStrictIpv4(host)
    if not ok:
      return (false, "ip em formato nao canonico")
    if not isPublicIpv4(nums[0], nums[1], nums[2], nums[3]):
      return (false, "ip nao publico")
    return (true, "")
  # IP disfarcado (0x7f.0.0.1, 0177.1...): rotulos todos numericos/hex
  var ipLike = true
  for label in host.split('.'):
    let l = if label.startsWith("0x"): label[2..^1] else: label
    if l.len == 0:
      ipLike = false
      break
    for ch in l:
      if ch notin {'0'..'9', 'a'..'f'}:
        ipLike = false
        break
    if not label.startsWith("0x"):
      for ch in label:
        if ch notin {'0'..'9'}:
          ipLike = false
  if ipLike:
    return (false, "ip em formato nao canonico")
  # Nome: precisa de ponto e nao pode ser interno
  if '.' notin host:
    return (false, "host sem dominio")
  if host == "localhost" or host.endsWith(".localhost") or
     host.endsWith(".local") or host.endsWith(".internal") or
     host.endsWith(".lan") or host.endsWith(".home") or
     host.endsWith(".corp") or host.endsWith(".intranet") or
     host == "metadata.google.internal":
    return (false, "host interno")
  for label in host.split('.'):
    if label.len == 0 or label.len > 63 or label.startsWith("-") or label.endsWith("-"):
      return (false, "host invalido")
    for ch in label:
      if ch notin {'a'..'z', '0'..'9', '-'}:
        return (false, "host invalido")
  (true, "")

proc checkResolvedHostPublic*(url: string): (bool, string) =
  ## Resolve o host e exige TODOS os enderecos publicos. IP literal ja foi
  ## julgado na sintaxe. Resta a janela classica de DNS rebinding entre esta
  ## conferencia e a conexao do httpclient (declarado no relatorio).
  let u = parseUri(url)
  var host = u.hostname.toLowerAscii()
  if host.endsWith("."):
    host = host[0 .. ^2]
  if isIpAddress(host):
    return (true, "")
  var info: ptr AddrInfo
  try:
    info = getAddrInfo(host, Port(0), AF_UNSPEC)
  except CatchableError:
    return (false, "dns nao resolveu")
  defer: freeAddrInfo(info)
  var cur = info
  var seen = 0
  while cur != nil:
    try:
      let ipStr = getAddrString(cur.ai_addr)
      let ip = parseIpAddress(ipStr)
      seen += 1
      if not isPublicIp(ip):
        return (false, "host resolve para ip nao publico")
    except CatchableError:
      return (false, "dns invalido")
    cur = cur.ai_next
  if seen == 0:
    return (false, "dns sem endereco")
  (true, "")

proc validatePublicUrl*(url: string): (bool, string) =
  let (ok, why) = validatePublicUrlSyntax(url)
  if not ok:
    return (false, why)
  checkResolvedHostPublic(url)

# ------------------------------------------------------------- static files

const StaticExts = [".html", ".htm", ".js", ".css", ".json", ".png", ".jpg",
                    ".jpeg", ".gif", ".svg", ".ico", ".webp", ".txt",
                    ".woff", ".woff2", ".webmanifest", ".xml", ".wasm",
                    ".avif", ".mp3", ".mp4", ".webm", ".ogg", ".pdf", ".csv"]

proc confinedStaticPath*(webDir, urlPath: string): string =
  ## Caminho absoluto dentro do webDir, ou "" se fugir/nao for servivel.
  if webDir.len == 0:
    return ""
  var decoded: string
  try:
    decoded = decodeUrl(urlPath)
  except CatchableError:
    return ""
  if '\x00' in decoded or '\\' in decoded:
    return ""
  var parts: seq[string] = @[]
  for part in decoded.split('/'):
    if part.len == 0 or part == ".":
      continue
    if part == "..":
      return "" # tentativa de fuga: recusa, nao normaliza em silencio
    if part.startsWith("."):
      return "" # dotfile/dotdir (.git, .env...) nunca serve
    parts.add(part)
  if parts.len == 0:
    return ""
  let ext = splitFile(parts[^1]).ext.toLowerAscii()
  if ext notin StaticExts:
    return ""
  let baseAbs = absolutePath(webDir)
  var full = baseAbs
  for part in parts:
    full = full / part
  full = absolutePath(full)
  if not (full == baseAbs or full.startsWith(baseAbs & DirSep)):
    return ""
  if fileExists(full):
    # symlink nao pode apontar para fora
    try:
      let realBase = expandFilename(baseAbs)
      let realFull = expandFilename(full)
      if not (realFull == realBase or realFull.startsWith(realBase & DirSep)):
        return ""
      return realFull
    except CatchableError:
      return ""
  ""

# ---------------------------------------------------------------- responses

proc corsHeaders(server: FloppyServer): seq[(string, string)] =
  if server.config.corsOrigin.len > 0:
    result = @[
      ("Access-Control-Allow-Origin", server.config.corsOrigin),
      ("Access-Control-Allow-Methods", "GET, POST, OPTIONS"),
      ("Access-Control-Allow-Headers", "Content-Type, X-Request-ID"),
      ("Vary", "Origin")
    ]

proc sendJsonResponse*(server: FloppyServer, req: Request, code: HttpCode,
                       data: JsonNode, reqId: string = "",
                       extraHeaders: seq[(string, string)] = @[]) {.async.} =
  var headerList = @[
    ("Content-Type", "application/json; charset=utf-8"),
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Server", ServerHeader)
  ]
  for h in extraHeaders:
    headerList.add(h)
  headerList.add(server.corsHeaders())
  if reqId.len > 0:
    headerList.add(("X-Request-ID", reqId))
  await req.respond(code, $data, newHttpHeaders(headerList))

proc sendTextResponse*(server: FloppyServer, req: Request, code: HttpCode,
                       content: string,
                       contentType: string = "text/html; charset=utf-8",
                       reqId: string = "",
                       extraHeaders: seq[(string, string)] = @[]) {.async.} =
  var headerList = @[
    ("Content-Type", contentType),
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Server", ServerHeader)
  ]
  for h in extraHeaders:
    headerList.add(h)
  headerList.add(server.corsHeaders())
  if reqId.len > 0:
    headerList.add(("X-Request-ID", reqId))
  await req.respond(code, content, newHttpHeaders(headerList))

proc resolveTargetURL*(input: string): string =
  let trimmed = input.strip()
  if trimmed.len == 0:
    return "https://www.r7.com"
  let lower = trimmed.toLowerAscii()

  # Search query prefixes
  for pfix in ["pesquisa ", "pesquisar ", "busca ", "buscar ", "google ", "? "]:
    if lower.startsWith(pfix):
      let query = trimmed[pfix.len .. ^1].strip()
      return "https://html.duckduckgo.com/html/?q=" & encodeUrl(query)

  case lower:
    of "r7", "www.r7", "r7.com": return "https://www.r7.com"
    of "g1", "www.g1", "g1.globo": return "https://g1.globo.com"
    of "globo", "www.globo", "globo.com": return "https://www.globo.com"
    of "uol", "www.uol", "uol.com.br": return "https://www.uol.com.br"
    of "terra", "terra.com.br": return "https://www.terra.com.br"
    of "cnn", "cnnbrasil": return "https://www.cnnbrasil.com.br"
    of "manafoot", "manafoot.com.br": return "https://manafoot.com.br"
    of "wikipedia", "wiki": return "https://pt.wikipedia.org"
    of "google": return "https://html.duckduckgo.com/html/?q=ultimas+noticias"
    else: discard

  if lower.startsWith("http://") or lower.startsWith("https://"):
    let noProto = if lower.startsWith("https://"): trimmed[8..^1] else: trimmed[7..^1]
    let host = if '/' in noProto: noProto[0 .. noProto.find('/') - 1] else: noProto
    let hostLower = host.toLowerAscii()
    case hostLower:
      of "r7": return "https://www.r7.com"
      of "manafoot": return "https://manafoot.com.br"
      of "g1": return "https://g1.globo.com"
      of "uol": return "https://www.uol.com.br"
      else:
        if '.' notin hostLower and ':' notin hostLower and '@' notin hostLower:
          return "https://www." & hostLower & ".com"
        return trimmed

  if ' ' in trimmed:
    return "https://html.duckduckgo.com/html/?q=" & encodeUrl(trimmed)

  # Esquema estranho (file:, javascript:, gopher:) volta como veio para a
  # validacao recusar; nao disfarca de https.
  let colonPos = lower.find(':')
  let slashPos = lower.find('/')
  if colonPos > 0 and (slashPos == -1 or colonPos < slashPos):
    let maybeScheme = lower[0 ..< colonPos]
    var schemeLike = maybeScheme[0] in {'a'..'z'}
    for ch in maybeScheme:
      if ch notin {'a'..'z', '0'..'9', '+', '-', '.'}:
        schemeLike = false
    # host:porta legitimo (example.com:8080) tem ponto no "esquema"
    if schemeLike and '.' notin maybeScheme:
      return trimmed

  if '.' in trimmed:
    return "https://" & trimmed

  return "https://www." & trimmed & ".com"

var reqCounter: int = 0

proc fetchMiniPage(target: string): Future[(bool, string, string)] {.async.} =
  ## (ok, corpo-ou-motivo, url-final). Redirect a mao, revalidando cada salto;
  ## teto de bytes lendo o stream; quem chama impoe o timeout total.
  var current = target
  var client = newAsyncHttpClient(
    userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36 FloppyURL-Nim/2.4.4",
    maxRedirects = 0)
  client.headers = newHttpHeaders([
    ("Accept-Language", "pt-BR,pt;q=0.9,en-US;q=0.8,en;q=0.7"),
    # Sem isto o Bing (e outros) manda gzip e o bodyStream entrega os bytes
    # comprimidos crus: o parser nao acha resultado nenhum (medido na
    # Oracle, busca voltava []). Quem economiza e o cliente do Floppy, que
    # recebe miniaturizado; a busca servidor->site vai sem compressao.
    ("Accept-Encoding", "identity"),
    ("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")])
  defer: client.close()
  for hop in 0 .. MaxMiniRedirects:
    let (okUrl, why) = validatePublicUrl(current)
    if not okUrl:
      return (false, "alvo recusado: " & why, current)
    let resp = await client.get(current)
    if resp.code in [Http301, Http302, Http303, Http307, Http308]:
      let loc = resp.headers.getOrDefault("Location")
      if loc.len == 0:
        return (false, "redirect sem destino", current)
      if hop == MaxMiniRedirects:
        return (false, "redirects demais", current)
      current = $combine(parseUri(current), parseUri(loc))
      continue
    let ctype = resp.headers.getOrDefault("Content-Type").toLowerAscii()
    if ctype.len > 0 and not (ctype.startsWith("text/") or
        ctype.startsWith("application/xhtml+xml") or
        ctype.startsWith("application/json")):
      return (false, "conteudo nao e pagina de texto", current)
    if resp.headers.hasKey("Content-Length"):
      try:
        if parseInt(resp.headers["Content-Length"]) > MaxMiniBytes:
          return (false, "pagina grande demais", current)
      except CatchableError:
        discard
    var body = newStringOfCap(64 * 1024)
    while true:
      let (hasData, chunk) = await resp.bodyStream.read()
      if not hasData:
        break
      body.add(chunk)
      if body.len > MaxMiniBytes:
        return (false, "pagina grande demais", current)
    return (true, body, current)
  (false, "redirects demais", current)

proc miniLimitOk(server: FloppyServer): bool =
  ## Mesmo limite da auditoria para /mini, /search e /pack que busca URL:
  ## 4 simultaneas e 60/minuto. Quem chama incrementa ao comecar a busca.
  let nowSec = getTime().toUnix()
  if nowSec - server.miniWindowStart >= 60:
    server.miniWindowStart = nowSec
    server.miniWindowCount = 0
  server.activeMini < MaxMiniConcurrent and
    server.miniWindowCount < MaxMiniPerMinute

proc queryParam(req: Request, name: string): string =
  for (k, v) in decodeQuery(req.url.query):
    if k == name: return v
  ""

proc handleTubeAudio(server: FloppyServer, req: Request,
                     reqId: string) {.async.} =
  ## Fluxo so de audio com Range/seek: repassa a faixa pedida ao
  ## googlevideo e entrega em pedacos, sem gravar nada. URL expirada
  ## (403) renova uma vez pelo extrator e tenta de novo.
  let id = req.queryParam("id")
  let quality = if req.queryParam("q") == "alta": "alta" else: "eco"
  if not validVideoId(id):
    await server.sendJsonResponse(req, Http400,
      %*{"error": "id de video invalido"}, reqId)
    return
  if server.activeAudio >= TubeMaxAudioConcurrent:
    await server.sendJsonResponse(req, Http429,
      %*{"error": "muitos audios tocando agora"}, reqId)
    return
  let rangeHeader = if req.headers.hasKey("Range"):
                      $req.headers["Range"] else: ""
  if rangeHeader.len > 0 and not validRangeHeader(rangeHeader):
    await server.sendJsonResponse(req, Http416,
      %*{"error": "faixa invalida"}, reqId)
    return
  server.activeAudio += 1
  try:
    for attempt in 0 .. 1:
      let (okVideo, video, why) = await tubeVideo(id, quality,
                                                  owner = true,
                                                  forceRefresh = attempt > 0)
      if not okVideo:
        await server.sendJsonResponse(req, Http502,
          %*{"error": why}, reqId)
        return
      var client = newAsyncHttpClient(maxRedirects = 3)
      client.headers = newHttpHeaders([("User-Agent", "Mozilla/5.0")])
      if rangeHeader.len > 0:
        client.headers["Range"] = rangeHeader
      try:
        let resp = await client.get(video.streamUrl)
        if resp.code == Http403 and attempt == 0:
          continue # link do fluxo expirou: renova e tenta uma vez
        if resp.code notin [Http200, Http206]:
          await server.sendJsonResponse(req, Http502,
            %*{"error": "o fluxo de audio recusou (" & $resp.code & ")"},
            reqId)
          return
        let ctype = if video.ext == "m4a": "audio/mp4" else: "audio/webm"
        var head = "HTTP/1.1 " & $resp.code & "\r\n" &
          "Content-Type: " & ctype & "\r\n" &
          "Accept-Ranges: bytes\r\n" &
          "X-Content-Type-Options: nosniff\r\n" &
          "Server: " & ServerHeader & "\r\n" &
          "X-Request-ID: " & reqId & "\r\n"
        if resp.headers.hasKey("Content-Length"):
          head.add("Content-Length: " & $resp.headers["Content-Length"] & "\r\n")
        if resp.headers.hasKey("Content-Range"):
          head.add("Content-Range: " & $resp.headers["Content-Range"] & "\r\n")
        head.add("\r\n")
        await req.client.send(head)
        var sent = 0
        while true:
          let (hasData, chunk) = await resp.bodyStream.read()
          if not hasData: break
          await req.client.send(chunk)
          sent += chunk.len
        logJson("INFO", "PocketTube audio",
                [("bytes", $sent), ("request_id", reqId)])
        return
      finally:
        client.close()
  except CatchableError as e:
    logJson("ERROR", "PocketTube audio failed",
            [("error", e.msg), ("request_id", reqId)])
  finally:
    server.activeAudio -= 1
    try: req.client.close()
    except CatchableError: discard

proc buscarBing(q: string, locale: LocaleBusca):
    Future[(seq[SearchItem], string)] {.async.} =
  ## (resultados, motivo-da-falha). Quem chama ja contou o limite
  ## (activeMini/janela). O Bing as vezes devolve pagina sem resultados
  ## para a mesma consulta e responde na tentativa seguinte (medido na
  ## Oracle): tenta de novo uma vez antes de devolver lista vazia. Sem
  ## locale explicito a segunda tentativa vai sem cc/setlang, como
  ## sempre foi; com locale explicito repete o mesmo mercado, para nao
  ## trocar o pais/idioma que o cliente pediu.
  var items: seq[SearchItem] = @[]
  var lastWhy = ""
  for attempt in 0 .. 1:
    let ep = if attempt == 0 or locale.explicito: bingSearchUrl(q, locale)
             else: "https://www.bing.com/search?q=" & encodeUrl(q)
    let fetchFut = fetchMiniPage(ep)
    let finished = await withTimeout(fetchFut, MiniTimeoutMs)
    if not finished:
      lastWhy = "a busca demorou demais"
      continue
    let (okFetch, bodyOrWhy, _) = fetchFut.read()
    if not okFetch:
      lastWhy = "falha na busca: " & bodyOrWhy
      continue
    items = parseBingResults(bodyOrWhy)
    if items.len > 0:
      break
    lastWhy = ""
  (items, lastWhy)

proc handleRequest*(server: FloppyServer, req: Request) {.async.} =
  let path = req.url.path
  reqCounter += 1
  let givenId = if req.headers.hasKey("X-Request-ID"):
                  sanitizeRequestId($req.headers["X-Request-ID"])
                else: ""
  let reqId = if givenId.len > 0: givenId
              else: "req-" & $getTime().toUnix() & "-" & $reqCounter

  # Log: metodo + caminho, nunca query/corpo/segredo.
  logJson("INFO", "Incoming HTTP request",
          [("path", path), ("method", $req.reqMethod), ("request_id", reqId)])

  # Buscador PocketWeb portado do Go (SearchHandler): /search?q= devolve
  # JSON [{title, snippet, url}] do Bing, resultados ja miniaturizados.
  # pais/idioma opcionais (ex.: &pais=us&idioma=en-US) escolhem o
  # mercado da busca; sem eles a resposta e a lista de sempre. Com
  # eles, a resposta vira objeto com consulta/pais/idioma/resultados.
  if path == "/search" or path == "/pesquisa":
    let q = req.queryParam("q")
    if q.strip().len == 0:
      await server.sendJsonResponse(req, Http400,
        %*{"error": "parâmetro 'q' obrigatório"}, reqId)
      return
    if q.len > 300:
      await server.sendJsonResponse(req, Http400,
        %*{"error": "busca longa demais"}, reqId)
      return
    let (localeOk, locale, localeErro) = parseLocaleBusca(
      req.queryParam("pais"), req.queryParam("idioma"))
    if not localeOk:
      await server.sendJsonResponse(req, Http400,
        %*{"error": localeErro}, reqId)
      return
    var n = 3
    if path == "/pesquisa" and req.queryParam("n").len > 0:
      try:
        n = parseInt(req.queryParam("n").strip())
      except CatchableError:
        n = 0
      if n < 1 or n > 5:
        await server.sendJsonResponse(req, Http400,
          %*{"error": "parâmetro 'n' inválido: use de 1 a 5"}, reqId)
        return
    # Orcamento de buscas: a pesquisa completa conta a busca + cada
    # pagina lida dentro do teto de 60/minuto.
    let custo = if path == "/pesquisa": 1 + n else: 1
    if not server.miniLimitOk() or
       server.miniWindowCount + custo > MaxMiniPerMinute:
      await server.sendJsonResponse(req, Http429,
        %*{"error": "muitas buscas agora, tente em instantes"}, reqId)
      return
    server.activeMini += 1
    server.miniWindowCount += custo
    try:
      let (items, lastWhy) = await buscarBing(q, locale)
      if items.len == 0 and lastWhy.len > 0:
        await server.sendJsonResponse(req,
          if lastWhy == "a busca demorou demais": Http504 else: Http502,
          %*{"error": lastWhy}, reqId)
        return
      if path == "/search":
        logJson("INFO", "PocketWeb search",
                [("results", $items.len), ("pais", locale.pais),
                 ("idioma", locale.idioma), ("request_id", reqId)])
        if locale.explicito:
          await server.sendJsonResponse(req, Http200, %*{
            "consulta": q, "pais": locale.pais, "idioma": locale.idioma,
            "resultados": searchItemsToJson(items)}, reqId)
        else:
          await server.sendJsonResponse(req, Http200,
                                        searchItemsToJson(items), reqId)
        return
      # Pesquisa completa: le as primeiras n paginas pelo mesmo caminho
      # validado do /mini (SSRF/DNS/redirect revalidados em cada salto),
      # em ondas de ate MaxMiniConcurrent, e devolve o texto
      # miniaturizado de cada uma. Falha numa pagina vira status/erro
      # daquela entrada, nao derruba a pesquisa.
      let escolhidos = items[0 ..< min(n, items.len)]
      var resultados = newSeq[ResultadoPesquisa](escolhidos.len)
      var onda = 0
      while onda < escolhidos.len:
        let fim = min(onda + MaxMiniConcurrent, escolhidos.len)
        var futuros: seq[Future[(bool, string, string)]] = @[]
        for i in onda ..< fim:
          futuros.add(fetchMiniPage(escolhidos[i].url))
        for j, fut in futuros:
          let i = onda + j
          var r = ResultadoPesquisa(item: escolhidos[i], status: "erro")
          let finished = await withTimeout(fut, MiniTimeoutMs)
          if not finished:
            r.erro = "a página demorou demais"
          else:
            let (okFetch, bodyOrWhy, _) = fut.read()
            if not okFetch:
              r.erro = bodyOrWhy
            else:
              r.bytesPagina = bodyOrWhy.len
              r.texto = truncarUtf8(
                cleanTags(stripHeavy(bodyOrWhy)), MaxTextoPesquisa)
              if r.texto.len > 0:
                r.status = "ok"
              else:
                r.status = "sem_texto"
                r.erro = "página sem texto legível"
          resultados[i] = r
        onda = fim
      let resposta = pesquisaToJson(q, locale, resultados)
      logJson("INFO", "PocketWeb pesquisa completa",
              [("results", $resultados.len), ("pais", locale.pais),
               ("idioma", locale.idioma),
               ("bytes", $resposta["bytes_resposta"].getInt()),
               ("request_id", reqId)])
      await server.sendJsonResponse(req, Http200, resposta, reqId)
    except CatchableError as e:
      logJson("ERROR", "PocketWeb search failed",
              [("error", e.msg), ("request_id", reqId)])
      await server.sendJsonResponse(req, Http502,
        %*{"error": "falha na busca"}, reqId)
    finally:
      server.activeMini -= 1
    return

  # PocketTube: YouTube so por fotos + audio, dentro do Floppy.
  # Dois modos: visitante (sem a conta do dono) e dono (senha, audio
  # economico com os cookies Premium). Nenhuma rota devolve cookie,
  # e-mail, nome da conta, historico ou acao na conta.
  let tubeOwner = sessionValid(sessionFromCookie(
    if req.headers.hasKey("Cookie"): $req.headers["Cookie"] else: ""))
  if path == "/tube/modo":
    await server.sendJsonResponse(req, Http200,
      %*{"dono": tubeOwner, "senha_definida": passwordDefined()}, reqId)
    return
  if path == "/tube/login" and req.reqMethod == HttpPost:
    var senha = ""
    try: senha = parseJson(req.body){"senha"}.getStr()
    except CatchableError: discard
    let (okLogin, whyLogin) = checkPassword(senha)
    if not okLogin:
      logJson("WARN", "PocketTube login recusado",
              [("request_id", reqId)])
      await server.sendJsonResponse(req, Http401,
        %*{"error": whyLogin}, reqId)
      return
    let sess = newSession()
    logJson("INFO", "PocketTube modo dono ligado",
            [("request_id", reqId)])
    await server.sendJsonResponse(req, Http200, %*{"dono": true}, reqId,
      @[("Set-Cookie", "tube_sessao=" & sess &
         "; HttpOnly; SameSite=Lax; Path=/tube; Max-Age=43200")])
    return
  if path == "/tube/logout" and req.reqMethod == HttpPost:
    dropSession(sessionFromCookie(
      if req.headers.hasKey("Cookie"): $req.headers["Cookie"] else: ""))
    await server.sendJsonResponse(req, Http200, %*{"dono": false}, reqId,
      @[("Set-Cookie",
         "tube_sessao=; HttpOnly; SameSite=Lax; Path=/tube; Max-Age=0")])
    return
  if path == "/tube/primeiro-acesso":
    await server.sendTextResponse(req, Http200, """<!DOCTYPE html>
<html lang="pt-BR"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>PocketTube — criar a senha do dono</title>
<style>body{margin:0;font-family:system-ui,sans-serif;background:#0f1419;color:#e6edf3}
main{max-width:520px;margin:auto;padding:24px 16px}input,button{width:100%;
padding:14px;margin:8px 0;border-radius:8px;font-size:1rem;box-sizing:border-box}
input{background:#161c24;color:#e6edf3;border:1px solid #2a3441}
button{background:#2ea043;color:#fff;border:0;font-weight:700}</style></head>
<body><main><h1>Criar a senha do dono do PocketTube</h1>
<p>Digite a senha que você quer usar para entrar no modo dono.
Pode ser a sua senha geral. Ela fica guardada no servidor só como
código embaralhado (hash), ninguém lê a senha de volta.</p>
<input id="s1" type="password" autocomplete="new-password" placeholder="Senha">
<input id="s2" type="password" autocomplete="new-password" placeholder="Repita a senha">
<button id="b">Guardar a senha</button><p id="m"></p></main>
<script>
var token=new URLSearchParams(location.search).get('token')||'';
document.getElementById('b').onclick=async function(){
  var s1=document.getElementById('s1').value,
      s2=document.getElementById('s2').value,
      m=document.getElementById('m');
  if(s1!==s2){m.textContent='As senhas não batem.';return;}
  var r=await fetch('/tube/definir-senha',{method:'POST',
    headers:{'Content-Type':'application/json'},
    body:JSON.stringify({token:token,senha:s1})});
  var d=await r.json().catch(function(){return{};});
  m.textContent=r.ok?'Senha guardada. Agora abra o PocketTube e toque em Entrar (dono).':
    'Não guardou: '+(d.error||r.status);
};
</script></body></html>""", "text/html; charset=utf-8", reqId)
    return
  if path == "/tube/definir-senha" and req.reqMethod == HttpPost:
    var token, senhaNova = ""
    try:
      let body = parseJson(req.body)
      token = body{"token"}.getStr()
      senhaNova = body{"senha"}.getStr()
    except CatchableError: discard
    let (okDef, whyDef) = definePassword(token, senhaNova)
    if not okDef:
      await server.sendJsonResponse(req, Http400,
        %*{"error": whyDef}, reqId)
      return
    logJson("INFO", "PocketTube senha do dono definida",
            [("request_id", reqId)])
    await server.sendJsonResponse(req, Http200, %*{"ok": true}, reqId)
    return
  if path == "/tube" or path == "/tube/":
    await server.sendTextResponse(req, Http200, PocketTubeHtml,
                                  "text/html; charset=utf-8", reqId)
    return
  if path == "/tube/search" or path == "/tube/video" or path == "/tube/next":
    if not server.miniLimitOk():
      await server.sendJsonResponse(req, Http429,
        %*{"error": "muitas buscas agora, tente em instantes"}, reqId)
      return
    server.activeMini += 1
    server.miniWindowCount += 1
    try:
      if path == "/tube/search":
        let q = req.queryParam("q")
        if q.strip().len == 0 or q.len > 300:
          await server.sendJsonResponse(req, Http400,
            %*{"error": "parâmetro 'q' obrigatório e curto"}, reqId)
          return
        let (ok, items, why) = await tubeSearch(q)
        if not ok:
          await server.sendJsonResponse(req, Http502,
            %*{"error": why}, reqId)
          return
        logJson("INFO", "PocketTube search",
                [("results", $items.len), ("request_id", reqId)])
        await server.sendJsonResponse(req, Http200,
          %*{"items": itemsToJson(items)}, reqId)
        return
      if path == "/tube/video":
        if not tubeOwner:
          # Visitante: nunca extrai com a conta do dono.
          await server.sendJsonResponse(req, Http401,
            %*{"error": "audio economico so do dono, com senha",
               "visitante": true}, reqId)
          return
        let id = req.queryParam("id")
        if not validVideoId(id):
          await server.sendJsonResponse(req, Http400,
            %*{"error": "id de video invalido"}, reqId)
          return
        let quality = if req.queryParam("q") == "alta": "alta" else: "eco"
        let (ok, video, why) = await tubeVideo(id, quality, owner = true)
        if not ok:
          await server.sendJsonResponse(req, Http502,
            %*{"error": why}, reqId)
          return
        await server.sendJsonResponse(req, Http200, %*{
          "id": video.id, "title": video.title, "channel": video.channel,
          "duration": video.duration, "description": video.description,
          "abr": video.abr, "ext": video.ext}, reqId)
        return
      # /tube/next
      let id = req.queryParam("id")
      if not validVideoId(id):
        await server.sendJsonResponse(req, Http400,
          %*{"error": "id de video invalido"}, reqId)
        return
      let (ok, items, why) = await tubeNext(
        req.queryParam("t")[0 ..< min(req.queryParam("t").len, 200)],
        req.queryParam("c")[0 ..< min(req.queryParam("c").len, 100)], id)
      if not ok:
        await server.sendJsonResponse(req, Http502,
          %*{"error": why}, reqId)
        return
      await server.sendJsonResponse(req, Http200,
        %*{"items": itemsToJson(items)}, reqId)
      return
    finally:
      server.activeMini -= 1
  if path == "/tube/audio":
    if not tubeOwner:
      await server.sendJsonResponse(req, Http401,
        %*{"error": "audio economico so do dono, com senha",
           "visitante": true}, reqId)
      return
    await server.handleTubeAudio(req, reqId)
    return

  # Pure Nim Web Miniaturizer Proxy: /mini?url=...
  if path == "/mini" or path == "/proxy":
    var queryInput = ""
    for (k, v) in decodeQuery(req.url.query):
      if k == "url" or k == "q":
        queryInput = v

    if queryInput.len == 0:
      await server.sendTextResponse(req, Http400,
        "<h1>Erro: parâmetro 'url' ou 'q' ausente</h1>",
        "text/html; charset=utf-8", reqId)
      return

    # Limite simples de uso (protege a maquininha e o alvo).
    if not server.miniLimitOk():
      await server.sendTextResponse(req, Http429,
        "<h1>Erro: muitas buscas agora, tente em instantes</h1>",
        "text/html; charset=utf-8", reqId)
      return

    let target = resolveTargetURL(queryInput)
    let (okSyntax, whySyntax) = validatePublicUrlSyntax(target)
    if not okSyntax:
      logJson("WARN", "Mini target refused",
              [("reason", whySyntax), ("request_id", reqId)])
      await server.sendTextResponse(req, Http403,
        "<h1>Erro: alvo recusado (" & escapeHtml(whySyntax) & ")</h1>",
        "text/html; charset=utf-8", reqId)
      return
    # Log so esquema+host, sem caminho/query que pode carregar segredo.
    let tu = parseUri(target)
    logJson("INFO", "Nim Proxy Miniaturizing target",
            [("host", tu.hostname), ("request_id", reqId)])

    server.activeMini += 1
    server.miniWindowCount += 1
    try:
      let fetchFut = fetchMiniPage(target)
      let finished = await withTimeout(fetchFut, MiniTimeoutMs)
      if not finished:
        logJson("ERROR", "Nim Proxy fetch timeout",
                [("host", tu.hostname), ("request_id", reqId)])
        await server.sendTextResponse(req, Http504,
          "<h1>Erro: o site demorou demais para responder</h1>",
          "text/html; charset=utf-8", reqId)
        return
      let (okFetch, bodyOrWhy, finalUrl) = fetchFut.read()
      if not okFetch:
        let code = if bodyOrWhy.startsWith("alvo recusado"): Http403 else: Http502
        logJson("ERROR", "Nim Proxy fetch failed",
                [("host", tu.hostname), ("error", bodyOrWhy),
                 ("request_id", reqId)])
        await server.sendTextResponse(req, code,
          "<h1>Erro ao acessar o site via Nim: " & escapeHtml(bodyOrWhy) & "</h1>",
          "text/html; charset=utf-8", reqId)
        return
      let cleaned = minifyHTML(injectPocketWebScript(
        stripHeavy(bodyOrWhy), finalUrl))
      await server.sendTextResponse(req, Http200, cleaned,
        "text/html; charset=utf-8", reqId,
        @[("X-Floppy-Original-Bytes", $bodyOrWhy.len),
         ("X-Floppy-Mini-Bytes", $cleaned.len),
         ("X-Floppy-Final-Url", finalUrl)])
    except CatchableError as e:
      logJson("ERROR", "Nim Proxy fetch failed",
              [("host", tu.hostname), ("error", e.msg), ("request_id", reqId)])
      await server.sendTextResponse(req, Http502,
        "<h1>Erro ao acessar o site via Nim</h1>",
        "text/html; charset=utf-8", reqId)
    finally:
      server.activeMini -= 1
    return

  # 1. P0.3: Rigid payload body size limit check (<= 1MB)
  if req.body.len > MaxBodyBytes:
    logJson("WARN", "Payload rejected: exceeds 1MB limit",
            [("size", $req.body.len), ("request_id", reqId)])
    await server.sendJsonResponse(req, Http413,
      %*{"error": "Payload Too Large: body exceeds maximum allowed 1MB"}, reqId)
    return

  # CORS Pre-flight (so responde CORS se uma origem foi configurada)
  if req.reqMethod == HttpOptions:
    var headerList = @[
      ("X-Content-Type-Options", "nosniff"),
      ("X-Frame-Options", "DENY"),
      ("X-Request-ID", reqId)
    ]
    headerList.add(server.corsHeaders())
    await req.respond(Http204, "", newHttpHeaders(headerList))
    return

  # P2.1: Healthcheck and Livez probes
  if path == "/health" or path == "/livez" or path == "/v1/health":
    let uptimeSec = int((getMonoTime() - server.startedAt).inSeconds)
    await server.sendJsonResponse(req, Http200, %*{
      "status": "online",
      "engine": "Nim 2.4.4 (FloppyURL Pure Engine)",
      "rtk": "enabled",
      "multi_ip": if server.router.hasSocks5: "active" else: "single",
      "uptime_seconds": uptimeSec
    }, reqId)
    return

  # Simulated 500 endpoint: desligado por padrao, so para teste explicito.
  if path == "/v1/simulate-error" and server.config.enableSimulateError:
    logJson("ERROR", "Simulated internal server error triggered",
            [("request_id", reqId)])
    await server.sendJsonResponse(req, Http500,
      %*{"error": "Internal Server Error", "code": 500}, reqId)
    return

  # Router: /v1/models
  if path == "/v1/models":
    if not server.config.enableRouter:
      await server.sendJsonResponse(req, Http404,
        %*{"error": "Router module is disabled"}, reqId)
      return
    await server.sendJsonResponse(req, Http200, getModelsList(), reqId)
    return

  # Router: /v1/chat/completions (resposta simulada, nao chama provedor)
  if path == "/v1/chat/completions":
    if not server.config.enableRouter:
      await server.sendJsonResponse(req, Http404,
        %*{"error": "Router module is disabled"}, reqId)
      return

    if req.reqMethod != HttpPost:
      await server.sendJsonResponse(req, Http405,
        %*{"error": "Method Not Allowed: use POST"}, reqId)
      return

    var parsedJson: JsonNode
    try:
      parsedJson = parseJson(req.body)
    except JsonParsingError as e:
      logJson("WARN", "Invalid JSON body received",
              [("error", e.msg), ("request_id", reqId)])
      await server.sendJsonResponse(req, Http400, %*{
        "error": "Bad Request: Invalid JSON payload",
        "detail": e.msg
      }, reqId)
      return

    let (statusCode, respJson) = server.router.handleChatCompletion(parsedJson)
    let httpCode = case statusCode:
      of 200: Http200
      of 400: Http400
      of 422: Http422
      else: Http500

    await server.sendJsonResponse(req, httpCode, respJson, reqId)
    return

  # PocketWeb Packager: /pack (201 Created on resource generation)
  if path == "/pack":
    var targetURL = ""
    var rawHTML = ""

    for (k, v) in decodeQuery(req.url.query):
      if k == "url":
        targetURL = v

    if req.body.len > 0:
      try:
        let bodyJson = parseJson(req.body)
        if bodyJson.hasKey("url"): targetURL = bodyJson["url"].getStr()
        if bodyJson.hasKey("html"): rawHTML = bodyJson["html"].getStr()
      except JsonParsingError:
        rawHTML = req.body

    if targetURL.len == 0:
      await server.sendJsonResponse(req, Http400,
        %*{"error": "Missing required 'url' parameter"}, reqId)
      return

    # /pack nao busca nada, mas o link embutido so pode ser http/https
    # (nada de javascript:/data:) e vai escapado no href.
    let lowerTarget = targetURL.strip().toLowerAscii()
    let colonPos = lowerTarget.find(':')
    let slashPos = lowerTarget.find('/')
    if colonPos > 0 and (slashPos == -1 or colonPos < slashPos) and
       not (lowerTarget.startsWith("http://") or
            lowerTarget.startsWith("https://")):
      await server.sendJsonResponse(req, Http400,
        %*{"error": "Only http/https URLs can be packed"}, reqId)
      return
    if targetURL.len > MaxUrlLen:
      await server.sendJsonResponse(req, Http400,
        %*{"error": "URL too long"}, reqId)
      return

    if rawHTML.len == 0:
      # Porte do PackHandler em Go: sem html no corpo, busca a URL de
      # verdade e empacota a pagina. Mesma validacao/limite do /mini.
      targetURL = resolveTargetURL(targetURL)
      let (okSyntax, whySyntax) = validatePublicUrlSyntax(targetURL)
      if not okSyntax:
        await server.sendJsonResponse(req, Http403,
          %*{"error": "alvo recusado: " & whySyntax}, reqId)
        return
      if not server.miniLimitOk():
        await server.sendJsonResponse(req, Http429,
          %*{"error": "muitas buscas agora, tente em instantes"}, reqId)
        return
      server.activeMini += 1
      server.miniWindowCount += 1
      try:
        let fetchFut = fetchMiniPage(targetURL)
        let finished = await withTimeout(fetchFut, MiniTimeoutMs)
        if not finished:
          await server.sendJsonResponse(req, Http504,
            %*{"error": "o site demorou demais para responder"}, reqId)
          return
        let (okFetch, bodyOrWhy, finalUrl) = fetchFut.read()
        if not okFetch:
          let code = if bodyOrWhy.startsWith("alvo recusado"): Http403
                     else: Http502
          await server.sendJsonResponse(req, code,
            %*{"error": "falha ao baixar: " & bodyOrWhy}, reqId)
          return
        rawHTML = bodyOrWhy
        targetURL = finalUrl
      except CatchableError as e:
        logJson("ERROR", "PocketWeb pack fetch failed",
                [("error", e.msg), ("request_id", reqId)])
        await server.sendJsonResponse(req, Http502,
          %*{"error": "falha ao baixar a pagina"}, reqId)
        return
      finally:
        server.activeMini -= 1

    let packRes = packHTML(rawHTML, targetURL)
    await server.sendJsonResponse(req, Http201, packRes.toJson(), reqId)
    return

  # Cara do buscador PocketWeb, servida pelo proprio Floppy (mesma origem):
  # busca em /search, clique abre pelo /pack, link interno repete o ciclo.
  # Embutida no binario para nao depender do index.html velho do webDir,
  # que chamava servicos de terceiros em vez do proprio /mini.
  if path == "/" or path == "/index.html" or path == "/busca":
    await server.sendTextResponse(req, Http200, PocketBuscaHtml,
                                  "text/html; charset=utf-8", reqId)
    return

  # Serve other static files, confined inside webDir
  if server.config.webDir.len > 0:
    let fullPath = confinedStaticPath(server.config.webDir, path)
    if fullPath.len > 0 and getFileSize(fullPath) <= MaxStaticBytes:
      let content = readFile(fullPath)
      let ext = splitFile(fullPath).ext.toLowerAscii()
      let mime = case ext:
        of ".html", ".htm": "text/html; charset=utf-8"
        of ".js": "application/javascript; charset=utf-8"
        of ".css": "text/css; charset=utf-8"
        of ".json": "application/json; charset=utf-8"
        of ".png": "image/png"
        of ".svg": "image/svg+xml"
        of ".wasm": "application/wasm"
        of ".jpg", ".jpeg": "image/jpeg"
        of ".gif": "image/gif"
        of ".webp": "image/webp"
        of ".ico": "image/x-icon"
        else: "application/octet-stream"
      await server.sendTextResponse(req, Http200, content, mime, reqId)
      return

  # Default 404 (sem refletir o caminho pedido)
  await server.sendJsonResponse(req, Http404, %*{"error": "Not Found"}, reqId)

proc startServer*(server: FloppyServer) {.async.} =
  server.isRunning = true
  server.startedAt = getMonoTime()
  let port = Port(server.config.port)
  let bindAddr = if server.config.bindAddr.len > 0: server.config.bindAddr
                 else: "127.0.0.1"
  logJson("INFO", "FloppyURL Pure Nim Server starting", [
    ("port", $server.config.port),
    ("bind", bindAddr),
    ("webDir", server.config.webDir),
    ("router", $server.config.enableRouter)
  ])

  proc cb(req: Request) {.async.} =
    await server.handleRequest(req)

  server.httpServer.listen(port, bindAddr)
  while server.isRunning:
    if server.httpServer.shouldAcceptRequest():
      await server.httpServer.acceptRequest(cb)
    else:
      await sleepAsync(10)

proc stopServer*(server: FloppyServer) =
  if server.isRunning:
    server.isRunning = false
    server.httpServer.close()
    logJson("INFO", "FloppyURL Pure Nim Server gracefully stopped")
