## FloppyURL 100% Pure Nim 2.4.4 Unified Executable
## Serves Web, RouterGo Gateway, RTK Token Kompressor, and PocketWeb Packager.

import std/[os, strutils, asyncdispatch, json]
import server
import rtk
import packager
import reader
import tubeauth

proc printBanner(port: int, webDir: string, router: bool) =
  echo "================================================================================"
  echo "🚀 FloppyURL Pure Nim 2.4.4 Engine (Zero External Dependencies)"
  echo "   • Runtime:      Nim 2.4.4 with ARC/ORC deterministic memory management"
  echo "   • Web Server:   Online at http://localhost:", port
  echo "   • Static Dir:   ", (if webDir.len > 0: webDir else: "(internal embedded)")
  echo "   • Router /v1:   ", (if router: "ENABLED (/v1/chat/completions, /v1/models)" else: "DISABLED")
  echo "   • RTK Engine:   Lossless single-pass linear byte scanner active"
  echo "================================================================================"

var globalServer: FloppyServer

proc onControlC() {.noconv.} =
  echo "\n[*] Interrupção capturada (SIGINT). Executando graceful shutdown..."
  if globalServer != nil:
    globalServer.stopServer()
  quit(0)

proc main() =
  var port = 8888
  var webDir = ""
  var enableRouter = false
  var bindAddr = getEnv("FLOPPY_BIND", "127.0.0.1")
  var corsOrigin = getEnv("FLOPPY_CORS_ORIGIN", "")
  var enableSimulateError = getEnv("FLOPPY_ENABLE_SIMULATE_ERROR", "") == "1"
  var cliRTK = false
  var rtkInput = ""
  var cliPack = false
  var packURL = ""

  let args = commandLineParams()
  if "-tube-setup-token" in args:
    # Primeiro acesso do dono: imprime o token uma vez (uso unico).
    let token = makeSetupToken()
    if token.len == 0:
      echo "ERRO ao gerar token"
      quit(1)
    echo token
    quit(0)
  if "--read" in args or "-read" in args:
    var response: JsonNode
    if args.len != 1:
      response = readerError("--read must be the only argument")
    else:
      try:
        response = readSnapshot(parseJson(readBounded(stdin)),
          proc(url: string): bool = validatePublicUrlSyntax(url)[0])
      except CatchableError:
        # Do not expose raw JSON, paths, or snippets from failed input.
        response = readerError("invalid or oversized reader input")
    echo $response
    if not response["ok"].getBool: quit(1)
    return
  var i = 0
  while i < args.len:
    let arg = args[i]
    if arg.startsWith("-serve:") or arg.startsWith("--serve:"):
      let prefixLen = if arg.startsWith("--serve:"): 8 else: 7
      port = parseInt(arg[prefixLen..^1])
    elif arg == "-serve" or arg == "--serve":
      if i + 1 < args.len:
        port = parseInt(args[i+1])
        i += 1
    elif arg.startsWith("-web-dir:") or arg.startsWith("--web-dir:"):
      let prefixLen = if arg.startsWith("--web-dir:"): 10 else: 9
      webDir = arg[prefixLen..^1]
    elif arg == "-web-dir" or arg == "--web-dir":
      if i + 1 < args.len:
        webDir = args[i+1]
        i += 1
    elif arg == "-router" or arg == "--router":
      enableRouter = true
    elif arg.startsWith("-bind:") or arg.startsWith("--bind:"):
      bindAddr = arg[arg.find(':') + 1 .. ^1]
    elif arg == "-bind" or arg == "--bind":
      if i + 1 < args.len:
        bindAddr = args[i+1]
        i += 1
    elif arg.startsWith("-cors-origin:") or arg.startsWith("--cors-origin:"):
      corsOrigin = arg[arg.find(':') + 1 .. ^1]
    elif arg == "-simulate-error" or arg == "--simulate-error":
      enableSimulateError = true
    elif arg == "-rtk" or arg == "--rtk":
      cliRTK = true
      if i + 1 < args.len and not args[i+1].startsWith("-"):
        rtkInput = args[i+1]
        i += 1
    elif arg.startsWith("-pack:") or arg.startsWith("--pack:"):
      cliPack = true
      let prefixLen = if arg.startsWith("--pack:"): 7 else: 6
      packURL = arg[prefixLen..^1]
    elif arg == "-pack" or arg == "--pack":
      cliPack = true
      if i + 1 < args.len and not args[i+1].startsWith("-"):
        packURL = args[i+1]
        i += 1
    i += 1

  # CLI mode: RTK
  if cliRTK:
    let content = if rtkInput.len > 0: rtkInput else: "sample output"
    stdout.write compressToolOutput(content)
    return

  # CLI mode: Pack
  if cliPack:
    let rawHTML = "<!DOCTYPE html><html><head><title>FloppyURL</title></head><body><h1>PocketWeb Pure Nim</h1><a href=\"" & escapeAttr(packURL) & "\">Launch</a></body></html>"
    let res = packHTML(rawHTML, packURL)
    echo pretty(res.toJson(), 2)
    return

  # Server Mode
  printBanner(port, webDir, enableRouter)
  let cfg = ServerConfig(
    port: port,
    webDir: webDir,
    enableRouter: enableRouter,
    bindAddr: bindAddr,
    corsOrigin: corsOrigin,
    enableSimulateError: enableSimulateError
  )
  let srv = newFloppyServer(cfg)

  # P0.4: Graceful shutdown handler
  globalServer = srv
  setControlCHook(onControlC)

  waitFor srv.startServer()

when isMainModule:
  main()
