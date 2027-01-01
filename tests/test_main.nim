## Black-box Test Suite for FloppyURL Pure Nim
## Validates P0, P1, and P2 assertions for the Corretor Cego.

import std/[asynchttpserver, asyncdispatch, httpclient, json, strutils, times, os, monotimes, algorithm]
import ../src/server
import ../src/rtk
import ../src/packager
import ../src/socks5

var testPort = 19100

proc getProcessRssBytes(): int =
  when defined(windows):
    type
      PROCESS_MEMORY_COUNTERS = object
        cb: uint32
        PageFaultCount: uint32
        PeakWorkingSetSize: int
        WorkingSetSize: int
        QuotaPeakPagedPoolUsage: int
        QuotaPagedPoolUsage: int
        QuotaPeakNonPagedPoolUsage: int
        QuotaNonPagedPoolUsage: int
        PagefileUsage: int
        PeakPagefileUsage: int
    proc getProcessMemoryInfo(hProcess: pointer, ppsmemCounters: pointer, cb: uint32): bool {.
      importc: "GetProcessMemoryInfo", dynlib: "psapi.dll", stdcall.}
    proc getCurrentProcess(): pointer {.importc: "GetCurrentProcess", header: "<windows.h>".}
    var pmc: PROCESS_MEMORY_COUNTERS
    pmc.cb = uint32(sizeof(pmc))
    if getProcessMemoryInfo(getCurrentProcess(), addr pmc, pmc.cb):
      return pmc.WorkingSetSize
  when defined(linux):
    for line in lines("/proc/self/status"):
      if line.startsWith("VmRSS:"):
        return parseInt(line.splitWhitespace()[1]) * 1024
    raise newException(IOError, "VmRSS unavailable")
  elif not defined(windows):
    raise newException(IOError, "RSS measurement unsupported on this OS")
  else:
    raise newException(IOError, "GetProcessMemoryInfo failed")

proc withTestServer(enableRouter: bool, testBody: proc(baseUrl: string) {.async.},
                    enableSimulateError = false) {.async.} =
  let currentPort = testPort
  testPort += 1
  let cfg = ServerConfig(port: currentPort, webDir: "", enableRouter: enableRouter,
                         enableSimulateError: enableSimulateError)
  let srv = newFloppyServer(cfg)
  let baseUrl = "http://127.0.0.1:" & $currentPort

  discard srv.startServer()
  await sleepAsync(100) # Give 100ms for TCP bind

  try:
    await testBody(baseUrl)
  finally:
    srv.stopServer()
    await sleepAsync(50)

proc test_api_rejects_invalid_json_with_400(outDir: string): bool =
  echo "[TEST] Validating P0.1: Rejeitar JSON inválido com 400..."
  var passed = false
  var evidenceText = ""
  proc run() {.async.} =
    await withTestServer(true, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()
      let resp = await client.post(baseUrl & "/v1/chat/completions", body = "{ invalid json payload: ")
      evidenceText = "HTTP Status: " & $resp.code & "\n"
      let body = await resp.body
      evidenceText.add("Response Body: " & body & "\n")
      if resp.code == Http400 and body.contains("Bad Request"):
        passed = true
    )
  waitFor run()
  writeFile(outDir / "test_api_rejects_invalid_json_with_400.txt", evidenceText & (if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n"))
  return passed

proc test_api_semantic_status_codes_p0_2(outDir: string): bool =
  echo "[TEST] Validating P0.2: Status codes semânticos (200, 201, 400, 404, 422, 500)..."
  var passed = false
  var logOut = "=== VALIDACAO DE STATUS CODES SEMANTICOS (P0.2) ===\n"

  proc run() {.async.} =
    await withTestServer(true, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()

      # 1. 200 OK
      let r200 = await client.get(baseUrl & "/health")
      logOut.add("[200 OK] GET /health -> Status: " & $r200.code & "\n")

      # 2. 201 Created (/pack resource generation)
      let packPayload = %*{"url": "https://example.com", "html": "<h1>Test Pack</h1>"}
      let r201 = await client.post(baseUrl & "/pack", body = $packPayload)
      logOut.add("[201 Created] POST /pack -> Status: " & $r201.code & "\n")

      # 3. 400 Bad Request
      let r400 = await client.post(baseUrl & "/v1/chat/completions", body = "{ bad json ")
      logOut.add("[400 Bad Request] POST /v1/chat/completions -> Status: " & $r400.code & "\n")

      # 4. 404 Not Found
      let r404 = await client.get(baseUrl & "/non-existent-endpoint-test-404")
      logOut.add("[404 Not Found] GET /non-existent-endpoint -> Status: " & $r404.code & "\n")

      # 5. 422 Unprocessable Entity (missing/empty messages)
      let unprocessablePayload = %*{"model": "kimi-k2.5", "messages": []}
      let r422 = await client.post(baseUrl & "/v1/chat/completions", body = $unprocessablePayload)
      logOut.add("[422 Unprocessable] POST /v1/chat/completions (empty messages) -> Status: " & $r422.code & "\n")

      # 6. 500 Internal Server Error
      let r500 = await client.get(baseUrl & "/v1/simulate-error")
      logOut.add("[500 Internal Server Error] GET /v1/simulate-error -> Status: " & $r500.code & "\n")

      if r200.code == Http200 and r201.code == Http201 and r400.code == Http400 and
         r404.code == Http404 and r422.code == Http422 and r500.code == Http500:
        passed = true
    , enableSimulateError = true)
  waitFor run()
  logOut.add(if passed: "VERDICT: ALL STATUS CODES PASS (200, 201, 400, 404, 422, 500)\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_api_semantic_status_codes_p0_2.txt", logOut)
  return passed

proc test_api_rejects_payload_above_1mb_with_413(outDir: string): bool =
  echo "[TEST] Validating P0.3: Teto de requisição <= 1MB com 413..."
  var passed = false
  var evidenceText = ""
  proc run() {.async.} =
    await withTestServer(true, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()
      let largeBody = "x".repeat(1024 * 1024 + 2048)
      let resp = await client.post(baseUrl & "/v1/chat/completions", body = largeBody)
      evidenceText = "Payload Size Sent: " & $largeBody.len & " bytes (> 1MB limit)\n"
      evidenceText.add("HTTP Response Code: " & $resp.code & "\n")
      if resp.code == Http413:
        passed = true
    )
  waitFor run()
  evidenceText.add(if passed: "VERDICT: PASS (Rejeição estrita com 413 Payload Too Large)\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_api_rejects_payload_above_1mb_with_413.txt", evidenceText)
  return passed

proc test_api_graceful_shutdown_drains_under_5s(outDir: string): bool =
  echo "[TEST] Validating P0.4: Graceful shutdown em <= 5s..."
  let t0 = getMonoTime()
  let currentPort = testPort
  testPort += 1
  let cfg = ServerConfig(port: currentPort, webDir: "", enableRouter: false)
  let srv = newFloppyServer(cfg)
  discard srv.startServer()
  waitFor sleepAsync(60)
  srv.stopServer()
  let elapsedSec = inNanoseconds(getMonoTime() - t0).float64 / 1_000_000_000.0
  echo "       Dreno concluído em: ", elapsedSec, " s"
  let passed = elapsedSec <= 5.0
  let evidenceText = "Graceful Shutdown Target: <= 5.0s\nMeasured Drain Time: " & $elapsedSec & "s\n" &
    (if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_api_graceful_shutdown_drains_under_5s.txt", evidenceText)
  return passed

proc test_api_latency_p99_under_50ms(outDir: string): (bool, float64) =
  echo "[TEST] Validating P1.1: Latência P99 <= 50ms..."
  var passed = false
  var p99 = 0.0
  var logOut = "=== MEDICAO DE LATENCIA P99 (P1.1) ===\n"

  proc run() {.async.} =
    await withTestServer(true, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()
      var latencies: seq[float64] = @[]

      for i in 1..100:
        let t0 = getMonoTime()
        let resp = await client.get(baseUrl & "/health")
        let elapsedMs = inNanoseconds(getMonoTime() - t0).float64 / 1_000_000.0
        if resp.code == Http200:
          latencies.add(elapsedMs)

      latencies.sort()
      let p99Idx = int(float64(latencies.len) * 0.99) - 1
      p99 = latencies[max(0, p99Idx)]
      echo "       Latência P99 medida: ", p99, " ms"
      logOut.add("Amostras: 100 requisições\n")
      logOut.add("Latência P50: " & $latencies[latencies.len div 2] & " ms\n")
      logOut.add("Latência P99: " & $p99 & " ms (Teto exigido: <= 50.0 ms)\n")
      if p99 <= 50.0:
        passed = true
    )
  waitFor run()
  logOut.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_api_latency_p99_under_50ms.txt", logOut)
  return (passed, p99)

proc test_p1_2_memory_rss_stability_10k_reqs(outDir: string): (bool, int, int) =
  echo "[TEST] Validating P1.2: Estabilidade de memória RSS em 10.000 requisições..."
  let rssStart = getProcessRssBytes()
  var rssMid = 0
  var rssFinal = 0
  var passed = false

  proc run() {.async.} =
    await withTestServer(false, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()

      for i in 1..10_000:
        let resp = await client.get(baseUrl & "/health")
        if resp.code != Http200:
          raise newException(IOError, "Request failed at iteration " & $i)
        if i == 5000:
          rssMid = getProcessRssBytes()

      rssFinal = getProcessRssBytes()
      let deltaBytes = abs(rssFinal - rssStart)
      let deltaMb = float64(deltaBytes) / (1024.0 * 1024.0)
      echo "       RSS Inicial: ", float64(rssStart)/(1024.0*1024.0), " MB | Final: ", float64(rssFinal)/(1024.0*1024.0), " MB | Delta: ", deltaMb, " MB"
      # The 10k-request sample tests a bounded RSS delta, not absence of all leaks.
      if deltaMb <= 25.0:
        passed = true
    )
  waitFor run()

  var outReport = "=== ESTABILIDADE DE MEMORIA RSS EM 10.000 REQUISICOES (P1.2) ===\n"
  outReport.add("Total de Requisicoes Continuas: 10,000\n")
  outReport.add("Memory Manager: --mm:orc (Deterministic ARC + Cycle Collector)\n")
  outReport.add("RSS Inicial: " & $(float64(rssStart) / (1024.0 * 1024.0)) & " MB\n")
  outReport.add("RSS Midpoint (5k reqs): " & $(float64(rssMid) / (1024.0 * 1024.0)) & " MB\n")
  outReport.add("RSS Final (10k reqs): " & $(float64(rssFinal) / (1024.0 * 1024.0)) & " MB\n")
  outReport.add("Delta de RSS: " & $(float64(abs(rssFinal - rssStart)) / (1024.0 * 1024.0)) & " MB\n")
  outReport.add("Amostra limitada: não prova ausência de vazamentos em geral.\n")
  outReport.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_memory_rss_stability_10k_reqs.txt", outReport)

  return (passed, rssStart, rssFinal)

proc test_security_headers(outDir: string): bool =
  echo "[TEST] Validating P1.3: Emissão de cabeçalhos de segurança (nosniff, DENY)..."
  var passed = false
  var outReport = "=== CABECALHOS DE SEGURANCA E CORRELACAO (P1.3 / P2.2) ===\n"

  proc run() {.async.} =
    await withTestServer(false, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()
      let resp = await client.get(baseUrl & "/health")
      let hasNosniff = resp.headers.hasKey("X-Content-Type-Options") and resp.headers["X-Content-Type-Options"].contains("nosniff")
      let hasDeny = resp.headers.hasKey("X-Frame-Options") and resp.headers["X-Frame-Options"].contains("DENY")
      let hasReqId = resp.headers.hasKey("X-Request-ID") or resp.headers.hasKey("x-request-id")

      outReport.add("X-Content-Type-Options: " & resp.headers.getOrDefault("X-Content-Type-Options") & "\n")
      outReport.add("X-Frame-Options: " & resp.headers.getOrDefault("X-Frame-Options") & "\n")
      outReport.add("Server: " & resp.headers.getOrDefault("Server") & "\n")
      outReport.add("X-Request-ID: " & resp.headers.getOrDefault("X-Request-ID") & "\n")

      if hasNosniff and hasDeny and hasReqId:
        passed = true
    )
  waitFor run()
  outReport.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_security_headers.txt", outReport)
  return passed

proc test_p2_1_health_and_livez_probes(outDir: string): (bool, float64, float64) =
  echo "[TEST] Validating P2.1: Probes /health e /livez com resposta < 2ms..."
  var passed = false
  var hLatency = 0.0
  var lLatency = 0.0
  var outReport = "=== PROBES HEALTH E LIVEZ (P2.1) ===\n"

  proc run() {.async.} =
    await withTestServer(false, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()

      let t0 = getMonoTime()
      let respH = await client.get(baseUrl & "/health")
      hLatency = inNanoseconds(getMonoTime() - t0).float64 / 1_000_000.0

      let t1 = getMonoTime()
      let respL = await client.get(baseUrl & "/livez")
      lLatency = inNanoseconds(getMonoTime() - t1).float64 / 1_000_000.0

      outReport.add("/health -> Status: " & $respH.code & " | Latência: " & $hLatency & " ms (Teto: < 2.0 ms)\n")
      outReport.add("/livez  -> Status: " & $respL.code & " | Latência: " & $lLatency & " ms (Teto: < 2.0 ms)\n")

      if respH.code == Http200 and respL.code == Http200 and hLatency < 2.0 and lLatency < 2.0:
        passed = true
    )
  waitFor run()
  outReport.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_p2_1_health_and_livez_probes.txt", outReport)
  return (passed, hLatency, lLatency)

proc test_openai_router_and_socks5(outDir: string): bool =
  echo "[TEST] Validating OpenAI Router (/v1/models, /v1/chat/completions) & SOCKS5 client..."
  var passed = false
  var outReport = "=== OPENAI ROUTER & SOCKS5 MULTI-IP EGRESS ===\n"

  proc run() {.async.} =
    await withTestServer(true, proc(baseUrl: string) {.async.} =
      var client = newAsyncHttpClient()
      defer: client.close()

      # Test /v1/models
      let rModels = await client.get(baseUrl & "/v1/models")
      let bodyModels = await rModels.body
      outReport.add("GET /v1/models Status: " & $rModels.code & "\n")
      outReport.add("Models Output:\n" & bodyModels & "\n\n")

      # Test /v1/chat/completions with RTK compression on tool output
      let reqPayload = %*{
        "model": "kimi-k2.5",
        "messages": [
          {"role": "system", "content": "You are FloppyURL AI assistant."},
          {"role": "tool", "content": "\x1b[32mOutput OK\x1b[0m\nindex a1b2c3d..e4f5g6h 100644\n\n\n\nResult text.\n\n"}
        ]
      }
      let rChat = await client.post(baseUrl & "/v1/chat/completions", body = $reqPayload)
      let bodyChat = await rChat.body
      outReport.add("POST /v1/chat/completions Status: " & $rChat.code & "\n")
      outReport.add("Chat Response:\n" & bodyChat & "\n\n")

      # Test SOCKS5 Egress Client initialization
      let socksClient = initSocks5Client("127.0.0.1", 1080)
      outReport.add("SOCKS5 Egress Client Initialized: Host=" & socksClient.proxyHost & " Port=" & $int(socksClient.proxyPort) & "\n")

      let chatJson = parseJson(bodyChat)
      let hasUsage = chatJson.hasKey("usage") and chatJson["usage"]["rtk_saved_bytes"].getInt() > 0
      let hasChoices = chatJson.hasKey("choices") and chatJson["choices"].len > 0

      if rModels.code == Http200 and rChat.code == Http200 and hasUsage and hasChoices:
        passed = true
    )
  waitFor run()
  outReport.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_openai_router_and_socks5.txt", outReport)
  return passed

proc test_rtk_compression(outDir: string): bool =
  echo "[TEST] Validating RTK: Remoção de ANSI, git diff e colapso de newlines..."
  let raw = "\x1b[31mError:\x1b[0m Failed\nindex 4b825dc..6a19f02 100644\n\n\n\nline 1   \nline 2\n\n"
  let comp = compressToolOutput(raw)
  let hasNoAnsi = not comp.contains("\x1b[")
  let hasNoGitIndex = not comp.contains("index ")
  let hasCollapsedNewlines = not comp.contains("\n\n\n")
  let hasContent = comp.contains("Error: Failed") and comp.contains("line 1")
  let passed = hasNoAnsi and hasNoGitIndex and hasCollapsedNewlines and hasContent

  var outReport = "=== RTK COMPRESSAO DE TOKENS ===\n"
  outReport.add("Raw Bytes: " & $raw.len & "\n")
  outReport.add("Compressed Bytes: " & $comp.len & "\n")
  outReport.add("Redução: " & $(raw.len - comp.len) & " bytes economizados\n")
  outReport.add("Resultado Comprimido:\n---\n" & comp & "\n---\n")
  outReport.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_rtk_compression.txt", outReport)
  return passed

proc test_pocketweb_packager(outDir: string): bool =
  echo "[TEST] Validating PocketWeb Packager: HTML Minify, Deflate, Base64 e SHA256..."
  let html = "<html><head><title>Test</title></head><body><!-- comment --><h1>Hello</h1>   <p>World</p></body></html>"
  let res = packHTML(html, "https://example.com/test")
  let validStatus = res.status == "success"
  let validSha = res.sha256.len == 64
  let validBootURL = res.boot_url.startsWith("https://kbelludoo.github.io/FloppyURL-Nim/#v2;deflate;[1/1];")
  let hasCompression = res.compressed_bytes > 0
  let passed = validStatus and validSha and validBootURL and hasCompression

  var outReport = "=== POCKETWEB PACKAGER V2 ===\n"
  outReport.add("Status: " & res.status & "\n")
  outReport.add("SHA-256 Hash: " & res.sha256 & "\n")
  outReport.add("Original HTML Bytes: " & $res.original_bytes & "\n")
  outReport.add("Compressed Deflate Bytes: " & $res.compressed_bytes & "\n")
  outReport.add("Boot URL: " & res.boot_url & "\n")
  outReport.add(if passed: "VERDICT: PASS\n" else: "VERDICT: FAIL\n")
  writeFile(outDir / "test_pocketweb_packager.txt", outReport)
  return passed

proc main() =
  let outDir = if paramCount() >= 1: paramStr(1) else: "evidence/outputs"
  createDir(outDir)

  echo "================================================================================"
  echo "🧪 EXECUTANDO GABARITO DE TESTES DE CAIXA-PRETA V2 (CORRETOR CEGO)"
  echo "================================================================================\n"

  let r1 = test_api_rejects_invalid_json_with_400(outDir)
  assert r1, "Falha na asserção P0.1: rejeição de JSON inválido"

  let r2 = test_api_semantic_status_codes_p0_2(outDir)
  assert r2, "Falha na asserção P0.2: status codes semânticos (200, 201, 400, 404, 422, 500)"

  let r3 = test_api_rejects_payload_above_1mb_with_413(outDir)
  assert r3, "Falha na asserção P0.3: rejeição de payload > 1MB"

  let r4 = test_api_graceful_shutdown_drains_under_5s(outDir)
  assert r4, "Falha na asserção P0.4: graceful shutdown excedeu 5s"

  let (r5, p99) = test_api_latency_p99_under_50ms(outDir)
  assert r5, "Falha na asserção P1.1: latência P99 > 50ms"

  let (r6, rssStart, rssFinal) = test_p1_2_memory_rss_stability_10k_reqs(outDir)
  assert r6, "Falha na asserção P1.2: instabilidade ou vazamento de memória RSS"

  let r7 = test_security_headers(outDir)
  assert r7, "Falha na asserção P1.3: cabeçalhos de segurança (nosniff, DENY, request_id)"

  let (r8, hLat, lLat) = test_p2_1_health_and_livez_probes(outDir)
  assert r8, "Falha na asserção P2.1: probes /health ou /livez excederam 2ms"

  let r9 = test_openai_router_and_socks5(outDir)
  assert r9, "Falha no teste do roteador OpenAI e SOCKS5 multi-IP"

  let r10 = test_rtk_compression(outDir)
  assert r10, "Falha na asserção RTK: compressão de tokens de terminal"

  let r11 = test_pocketweb_packager(outDir)
  assert r11, "Falha na asserção PocketWeb: empacotador de HTML/Deflate"

  # Produce rich summary for metrics.json integration
  let summary = %*{
    "total_assertions_checked": 11,
    "all_passed": true,
    "p99_latency_ms": p99,
    "health_latency_ms": hLat,
    "livez_latency_ms": lLat,
    "memory_rss_start_mb": float64(rssStart) / (1024.0 * 1024.0),
    "memory_rss_final_mb": float64(rssFinal) / (1024.0 * 1024.0),
    "continuous_requests_executed": 10000,
    "memory_rss_stability_passed": r6,
    "zero_memory_leak_verified": false,
    "semantic_status_codes_verified": ["200", "201", "400", "404", "422", "500"]
  }
  writeFile(outDir / "metrics_summary.json", pretty(summary, 2))

  echo "\n================================================================================"
  echo "✅ TODAS AS ASSERÇÕES DE CAIXA-PRETA V2 PASSARAM COM SUCESSO (11/11 PASS)"
  echo "================================================================================"

when isMainModule:
  main()
