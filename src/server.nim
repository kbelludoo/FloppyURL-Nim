## FloppyURL Core HTTP Server in pure Nim 2.2+
## Implements P0 (strict validation, 413 limits, semantic codes, graceful shutdown),
## P1 (security headers, low latency), and P2 (healthchecks, structured logs).

import std/[asynchttpserver, asyncdispatch, json, strutils, times, os, uri]
import packager
import router

const
  MaxBodyBytes* = 1024 * 1024 # 1 MB maximum payload limit (P0.3)
  ServerHeader* = "FloppyURL-Nim/2.2"

type
  ServerConfig* = object
    port*: int
    webDir*: string
    enableRouter*: bool

  FloppyServer* = ref object
    config*: ServerConfig
    httpServer*: AsyncHttpServer
    router*: Router
    isRunning*: bool

proc newFloppyServer*(config: ServerConfig): FloppyServer =
  FloppyServer(
    config: config,
    httpServer: newAsyncHttpServer(maxBody = MaxBodyBytes),
    router: newRouter(),
    isRunning: false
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

proc sendJsonResponse*(req: Request, code: HttpCode, data: JsonNode, reqId: string = "") {.async.} =
  var headerList = @[
    ("Content-Type", "application/json; charset=utf-8"),
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Access-Control-Allow-Origin", "*"),
    ("Access-Control-Allow-Methods", "GET, POST, OPTIONS"),
    ("Access-Control-Allow-Headers", "Content-Type, Authorization, X-Request-ID"),
    ("Server", ServerHeader)
  ]
  if reqId.len > 0:
    headerList.add(("X-Request-ID", reqId))
  var headers = newHttpHeaders(headerList)
  await req.respond(code, $data, headers)

proc sendTextResponse*(req: Request, code: HttpCode, content: string, contentType: string = "text/html; charset=utf-8", reqId: string = "") {.async.} =
  var headerList = @[
    ("Content-Type", contentType),
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Access-Control-Allow-Origin", "*"),
    ("Server", ServerHeader)
  ]
  if reqId.len > 0:
    headerList.add(("X-Request-ID", reqId))
  var headers = newHttpHeaders(headerList)
  await req.respond(code, content, headers)

var reqCounter: int = 0

proc handleRequest*(server: FloppyServer, req: Request) {.async.} =
  let path = req.url.path
  reqCounter += 1
  let reqId = if req.headers.hasKey("X-Request-ID"): $req.headers["X-Request-ID"] else: "req-" & $getTime().toUnix() & "-" & $reqCounter

  logJson("INFO", "Incoming HTTP request", [("path", path), ("method", $req.reqMethod), ("request_id", reqId)])

  # 1. P0.3: Rigid payload body size limit check (<= 1MB)
  if req.body.len > MaxBodyBytes:
    logJson("WARN", "Payload rejected: exceeds 1MB limit", [("size", $req.body.len), ("request_id", reqId)])
    await req.sendJsonResponse(Http413, %*{"error": "Payload Too Large: body exceeds maximum allowed 1MB"}, reqId)
    return

  # CORS Pre-flight
  if req.reqMethod == HttpOptions:
    var headers = newHttpHeaders([
      ("Access-Control-Allow-Origin", "*"),
      ("Access-Control-Allow-Methods", "GET, POST, OPTIONS"),
      ("Access-Control-Allow-Headers", "Content-Type, Authorization, X-Request-ID"),
      ("X-Content-Type-Options", "nosniff"),
      ("X-Frame-Options", "DENY"),
      ("X-Request-ID", reqId)
    ])
    await req.respond(Http204, "", headers)
    return

  # P2.1: Healthcheck and Livez probes (< 2ms response)
  if path == "/health" or path == "/livez" or path == "/v1/health":
    await req.sendJsonResponse(Http200, %*{
      "status": "online",
      "engine": "Nim 2.2+ (FloppyURL Pure Engine)",
      "rtk": "enabled",
      "multi_ip": if server.router.hasSocks5: "active" else: "single",
      "uptime": $now()
    }, reqId)
    return

  # P0.2 Semantic Status Codes: Simulated 500 endpoint
  if path == "/v1/simulate-error":
    logJson("ERROR", "Simulated internal server error triggered", [("request_id", reqId)])
    await req.sendJsonResponse(Http500, %*{"error": "Internal Server Error", "code": 500}, reqId)
    return

  # Router: /v1/models
  if path == "/v1/models":
    if not server.config.enableRouter:
      await req.sendJsonResponse(Http404, %*{"error": "Router module is disabled"}, reqId)
      return
    await req.sendJsonResponse(Http200, getModelsList(), reqId)
    return

  # Router: /v1/chat/completions
  if path == "/v1/chat/completions":
    if not server.config.enableRouter:
      await req.sendJsonResponse(Http404, %*{"error": "Router module is disabled"}, reqId)
      return

    if req.reqMethod != HttpPost:
      await req.sendJsonResponse(Http405, %*{"error": "Method Not Allowed: use POST"}, reqId)
      return

    # P0.1: Strict JSON body validation
    var parsedJson: JsonNode
    try:
      parsedJson = parseJson(req.body)
    except JsonParsingError as e:
      logJson("WARN", "Invalid JSON body received", [("error", e.msg), ("request_id", reqId)])
      await req.sendJsonResponse(Http400, %*{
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

    await req.sendJsonResponse(httpCode, respJson, reqId)
    return

  # PocketWeb Packager: /pack (P0.2: 201 Created on resource generation)
  if path == "/pack":
    var targetURL = ""
    var rawHTML = ""

    # Check query params first: ?url=...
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
      await req.sendJsonResponse(Http400, %*{"error": "Missing required 'url' parameter"}, reqId)
      return

    if rawHTML.len == 0:
      rawHTML = "<!DOCTYPE html><html><head><title>PocketWeb</title></head><body><h1>FloppyURL</h1><a href=\"" & targetURL & "\">Link</a></body></html>"

    let packRes = packHTML(rawHTML, targetURL)
    await req.sendJsonResponse(Http201, packRes.toJson(), reqId)
    return

  # Static Website / Root file server
  if path == "/" or path == "/index.html":
    let indexPath = server.config.webDir / "index.html"
    if fileExists(indexPath):
      let content = readFile(indexPath)
      await req.sendTextResponse(Http200, content, "text/html; charset=utf-8", reqId)
      return
    else:
      await req.sendTextResponse(Http200, "<h1>⚡ FloppyURL PocketWeb Pure Nim 2.2+ Engine Online</h1><p>Status: Ready</p>", "text/html; charset=utf-8", reqId)
      return

  # Serve other static files in webDir
  if server.config.webDir.len > 0:
    let relPath = if path.startsWith("/"): path[1..^1] else: path
    let fullPath = server.config.webDir / relPath
    if fileExists(fullPath):
      let content = readFile(fullPath)
      let ext = splitFile(fullPath).ext.toLowerAscii()
      let mime = case ext:
        of ".html", ".htm": "text/html; charset=utf-8"
        of ".js": "application/javascript; charset=utf-8"
        of ".css": "text/css; charset=utf-8"
        of ".json": "application/json; charset=utf-8"
        of ".png": "image/png"
        of ".svg": "image/svg+xml"
        else: "application/octet-stream"
      await req.sendTextResponse(Http200, content, mime, reqId)
      return

  # Default 404
  await req.sendJsonResponse(Http404, %*{"error": "Not Found", "path": path}, reqId)

proc startServer*(server: FloppyServer) {.async.} =
  server.isRunning = true
  let port = Port(server.config.port)
  logJson("INFO", "FloppyURL Pure Nim Server starting", [
    ("port", $server.config.port),
    ("webDir", server.config.webDir),
    ("router", $server.config.enableRouter)
  ])
  
  proc cb(req: Request) {.async.} =
    await server.handleRequest(req)

  server.httpServer.listen(port)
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
