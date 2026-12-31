## Testes de seguranca do FloppyURL (SSRF, traversal, escape, CORS, health).
## Rodar: nim r -d:release -d:ssl --mm:orc tests/test_security.nim

import std/[asyncdispatch, httpclient, json, strutils, os]
import ../src/server
import ../src/packager

var passed = 0
var failed = 0

proc check(name: string, cond: bool) =
  if cond:
    passed += 1
    echo "[OK] ", name
  else:
    failed += 1
    echo "[FALHOU] ", name

proc refused(url: string): bool =
  not validatePublicUrlSyntax(url)[0]

proc allowed(url: string): bool =
  validatePublicUrlSyntax(url)[0]

# --- SSRF: sintaxe/host ---
check("localhost recusado", refused("http://localhost:8888/health"))
check("sub.localhost recusado", refused("http://x.localhost/"))
check("127.0.0.1 recusado", refused("http://127.0.0.1/"))
check("127.1 forma curta recusada", refused("http://127.1/"))
check("2130706433 inteiro recusado", refused("http://2130706433/"))
check("0x7f.0.0.1 recusado", refused("http://0x7f.0.0.1/"))
check("0177.0.0.1 octal recusado", refused("http://0177.0.0.1/"))
check("10.x privado recusado", refused("http://10.0.0.5/"))
check("172.16 privado recusado", refused("http://172.16.0.1/"))
check("192.168 privado recusado", refused("http://192.168.1.1/"))
check("169.254.169.254 metadata recusado", refused("http://169.254.169.254/latest/meta-data/"))
check("metadata.google.internal recusado", refused("http://metadata.google.internal/"))
check("100.64 CGNAT recusado", refused("http://100.64.0.1/"))
check("0.0.0.0 recusado", refused("http://0.0.0.0/"))
check("multicast recusado", refused("http://224.0.0.1/"))
check("::1 recusado", refused("http://[::1]/"))
check("fe80 link-local recusado", refused("http://[fe80::1]/"))
check("fd00 unique-local recusado", refused("http://[fd00::1]/"))
check("::ffff:127.0.0.1 recusado", refused("http://[::ffff:127.0.0.1]/"))
check("host sem ponto recusado", refused("https://intranet/"))
check("host .local recusado", refused("https://printer.local/"))
check("host .internal recusado", refused("https://db.internal/"))
check("file:// recusado", refused("file:///etc/passwd"))
check("gopher recusado", refused("gopher://example.com/"))
check("credencial na url recusada", refused("https://user:pass@example.com/"))
check("porta 22 recusada", refused("https://example.com:22/"))
check("porta 8888 recusada", refused("http://example.com:8888/"))
check("espaco na url recusado", refused("https://example.com/a b"))
check("example.com permitido", allowed("https://example.com/"))
check("example.com:8443 permitido", allowed("https://example.com:8443/x?y=1"))
check("ip publico permitido", allowed("https://8.8.8.8/"))
check("duckduckgo permitido", allowed("https://html.duckduckgo.com/html/?q=teste"))
check("resolve alias r7", resolveTargetURL("r7") == "https://www.r7.com")
check("resolve busca", resolveTargetURL("buscar clima").startsWith("https://html.duckduckgo.com/"))
check("resolve localhost nao vira publico",
      refused(resolveTargetURL("http://localhost:8888/health")))

# --- Escape ---
check("escapeHtml", escapeHtml("<a href=\"x\">&'") ==
      "&lt;a href=&quot;x&quot;&gt;&amp;&#39;")
let injected = injectPocketWebScript("<html><head></head><body>x</body></html>",
                                     "https://example.com/\"><script>alert(1)</script>")
check("base href escapado", not injected.contains("\"><script>alert(1)"))
check("request-id limpo", sanitizeRequestId("abc-123_X.y") == "abc-123_X.y")
check("request-id sujo recusado", sanitizeRequestId("a b\r\nX: y") == "")

# --- Confinamento estatico ---
let tmpBase = getTempDir() / "floppy-test-web"
let webDir = tmpBase / "web"
createDir(webDir / "sub")
createDir(tmpBase / ".git")
writeFile(webDir / "index.html", "<h1>oi</h1>")
writeFile(webDir / "sub" / "app.js", "console.log(1)")
writeFile(webDir / ".env", "SEGREDO=1")
writeFile(tmpBase / "segredo.txt", "fora")
writeFile(tmpBase / ".git" / "config", "gitconfig")
check("index confinado ok", confinedStaticPath(webDir, "/index.html").endsWith("index.html"))
check("sub/app.js ok", confinedStaticPath(webDir, "/sub/app.js").endsWith("app.js"))
check("../ fuga recusada", confinedStaticPath(webDir, "/../segredo.txt") == "")
check("%2e%2e fuga recusada", confinedStaticPath(webDir, "/%2e%2e/segredo.txt") == "")
check("sub/../../ fuga recusada", confinedStaticPath(webDir, "/sub/../../segredo.txt") == "")
check(".env recusado", confinedStaticPath(webDir, "/.env") == "")
check(".git/config recusado", confinedStaticPath(webDir, "/.git/config") == "")
check("extensao .nim recusada", confinedStaticPath(webDir, "/server.nim") == "")
check("backslash recusado", confinedStaticPath(webDir, "/..\\segredo.txt") == "")

# --- Integracao HTTP local ---
proc integration() {.async.} =
  let cfg = ServerConfig(port: 19231, webDir: webDir, enableRouter: true,
                         bindAddr: "127.0.0.1")
  let srv = newFloppyServer(cfg)
  discard srv.startServer()
  await sleepAsync(150)
  var client = newAsyncHttpClient(maxRedirects = 0)
  defer:
    client.close()
    srv.stopServer()
  let base = "http://127.0.0.1:19231"

  let health = await client.get(base & "/health")
  let healthBody = parseJson(await health.body)
  check("health 200 + uptime_seconds", health.code == Http200 and
        healthBody.hasKey("uptime_seconds"))
  check("sem CORS por padrao",
        not health.headers.hasKey("Access-Control-Allow-Origin"))

  let sim = await client.get(base & "/v1/simulate-error")
  check("simulate-error desligado (404)", sim.code == Http404)

  for alvo in ["http://localhost:8888/health", "http://127.0.0.1/",
               "http://169.254.169.254/latest/meta-data/",
               "http://10.0.0.1/", "file:///etc/passwd"]:
    let r = await client.get(base & "/mini?url=" & alvo)
    check("mini recusa " & alvo, r.code == Http403)

  let trav = await client.get(base & "/../segredo.txt")
  check("traversal HTTP 404", trav.code == Http404)
  let trav2 = await client.get(base & "/%2e%2e/segredo.txt")
  check("traversal codificado HTTP 404", trav2.code == Http404)
  let env = await client.get(base & "/.env")
  check(".env HTTP 404", env.code == Http404)
  let idx = await client.get(base & "/")
  check("index servido", idx.code == Http200 and
    (await idx.body).contains("Buscar e navegar com economia"))

  let packBad = await client.post(base & "/pack",
    body = $ %*{"url": "javascript:alert(1)"})
  check("pack javascript recusado", packBad.code == Http400)
  let packOk = await client.post(base & "/pack",
    body = $ %*{"url": "https://example.com", "html": "<h1>oi</h1>"})
  check("pack https ok 201", packOk.code == Http201)
  let packInternal = await client.get(
    base & "/pack?url=http://169.254.169.254/latest/meta-data/")
  check("pack busca alvo interno recusado 403", packInternal.code == Http403)
  let searchNoQ = await client.get(base & "/search")
  check("search sem q recusado 400", searchNoQ.code == Http400)

  let models = await client.get(base & "/v1/models")
  check("models ok", models.code == Http200)

waitFor integration()

echo "RESULTADO: ", passed, " passaram, ", failed, " falharam"
if failed > 0:
  quit(1)
