import std/[unittest, os, strutils, json, tempfiles]
import ../src/mini_ia
import ../src/[packager, pack_observer]

suite "mini IA FloppyURL":
  test "empacotamento ternario sem erro":
    let ia = novaMiniIaFloppy()
    let bytes = ia.pesosEmpacotados()
    check bytes.len == 2  # 10 pesos, 5 por byte
    let lidos = desempacotarTernario(bytes, 10)
    check lidos == @[1, -1, 1, 0, -1, 1, 0, 1, 1, -1]
  test "sem dados mantem padrao e limites":
    let a = novaMiniIaFloppy().ajustar(MedidasFloppy())
    check a.nivelMiniaturizacao == 1
    check a.timeoutSocksMs == 5_000
    let extremo = novaMiniIaFloppy().ajustar(MedidasFloppy(
      tamanhoPaginaBytes: 10_000_000, latenciaMs: 99_000,
      errosRecentes: 99, bandaKbps: 1))
    check extremo.nivelMiniaturizacao <= 3
    check extremo.timeoutSocksMs <= 10_000
    check extremo.timeoutSocksMs >= 2_000
  test "pagina grande e banda baixa sobem o nivel":
    let a = novaMiniIaFloppy().ajustar(MedidasFloppy(
      tamanhoPaginaBytes: 900_000, latenciaMs: 2_500, bandaKbps: 100))
    check a.nivelMiniaturizacao >= 2
  test "aprendizado muda a saida":
    var ia = novaMiniIaFloppy()
    let m = MedidasFloppy(tamanhoPaginaBytes: 600_000,
                          latenciaMs: 2_000, bandaKbps: 100)
    let antes = ia.ajustar(m).timeoutSocksMs
    ia.aprender(m, saida = 1, funcionou = false)
    ia.aprender(m, saida = 1, funcionou = false)
    check ia.ajustar(m).timeoutSocksMs != antes
  test "log persistente: aprender grava e carregar retoma":
    let log = getTempDir() / "mini_ia_log_test_FloppyURL-Nim.log"
    removeFile(log)
    var ia = carregarMiniIaFloppy(log)  # ausente = iniciais, sem crash
    check ia.pesos == novaMiniIaFloppy().pesos
    let m = MedidasFloppy(tamanhoPaginaBytes: 500_000, latenciaMs: 3_000, errosRecentes: 5)
    ia.aprender(m, saida = 1, funcionou = false)
    ia.aprender(m, saida = 1, funcionou = false)
    let conteudo = readFile(log)
    check conteudo.contains("ts=")
    check conteudo.contains("entradas=")
    check conteudo.contains("ajuste=1")
    check conteudo.contains("resultado=ruim")
    check conteudo.contains("pesos=")
    let retomada = carregarMiniIaFloppy(log)
    check retomada.pesos == ia.pesos
    check retomada.ajustar(m).timeoutSocksMs == ia.ajustar(m).timeoutSocksMs
    writeFile(log, conteudo & "linha corrompida pesos=zz\n")
    check carregarMiniIaFloppy(log).pesos == ia.pesos
    removeFile(log)
  test "packHTML real mede etapas e nao treina por reducao":
    let work = createTempDir("floppy_obs_", "")
    let cwd = getCurrentDir()
    defer:
      setCurrentDir(cwd)
      removeDir(work)
    setCurrentDir(work)
    let legacy = "ts=1 entradas=1,1,1,1,1 ajuste=0 resultado=bom pesos=0000\n"
    writeFile("mini_ia.log", legacy)
    let url = "https://example.invalid/PRIVATE_URL_234"
    let html = "<html><body>" & repeat("<!-- comment -->   <p>  PRIVATE_HTML_345  </p> ", 20000) & "</body></html>"
    let res = packHTML(html, url)
    let row = parseJson(readFile(PackObservationLog))
    let suggestion = novaMiniIaFloppy().ajustar(MedidasFloppy(tamanhoPaginaBytes: html.len))
    check res.status == "success"
    check res.nivel_mini_ia == suggestion.nivelMiniaturizacao
    check res.timeout_socks_ms == suggestion.timeoutSocksMs
    check row["schema"].getInt() == 1
    check row["original_bytes"].getInt() == html.len
    let stripped = stripHeavy(html)
    let injected = injectPocketWebScript(stripped, url)
    let expected = if suggestion.nivelMiniaturizacao == 0: injected else: minifyHTML(injected)
    check row["stripped_bytes"].getInt() == stripped.len
    check row["injected_bytes"].getInt() == injected.len
    check row["packed_input_bytes"].getInt() == expected.len
    check row["compressed_bytes"].getInt() == res.compressed_bytes
    check row["encoded_chars"].getInt() == res.encoded_chars
    check row["action_applied"].getBool() == (suggestion.nivelMiniaturizacao != 0)
    check row["suggested_level"].getInt() == suggestion.nivelMiniaturizacao
    check row["timeout_suggested_ms"].getInt() == res.timeout_socks_ms
    check not row["timeout_applied"].getBool()
    check row["elapsed_us"].getBiggestInt() >= 0
    check row["reward"].kind == JNull
    let raw = readFile(PackObservationLog)
    check not raw.contains("PRIVATE_URL_234")
    check not raw.contains("PRIVATE_HTML_345")
    check not raw.contains(res.sha256)
    check readFile("mini_ia.log") == legacy
    discard packHTML("", url)
    let rows = readFile(PackObservationLog).strip().splitLines()
    require rows.len == 2
    let empty = parseJson(rows[1])
    check empty["original_bytes"].getInt() == 0
    check empty["compressed_to_original"].kind == JNull
    check empty["reward"].kind == JNull

  test "pagina pequena registra expansao em vez de reducao falsa":
    let work = createTempDir("floppy_small_", "")
    let cwd = getCurrentDir()
    defer:
      setCurrentDir(cwd)
      removeDir(work)
    setCurrentDir(work)
    let res = packHTML("x", "https://example.invalid/")
    let row = parseJson(readFile(PackObservationLog))
    check res.compressed_bytes > 1
    check row["compressed_to_original"].getFloat() == float(res.compressed_bytes)
    check row["reward"].kind == JNull

  test "observador nao grava em arquivo cheio, pasta ou link":
    let work = createTempDir("floppy_cap_", "")
    defer: removeDir(work)
    let cap = work / "full.jsonl"
    writeFile(cap, repeat('x', 16 * 1024 * 1024))
    observePack(1, 1, 2, 2, 4, 6, 1, 5000, true, 10, cap)
    check getFileSize(cap) == 16 * 1024 * 1024
    observePack(1, 1, 2, 2, 4, 6, 1, 5000, true, 10, work)
    check dirExists(work)
    let fresh = work / "fresh.jsonl"
    observePack(1, 1, 2, 2, 4, 6, 1, 5000, true, 10, fresh)
    check parseJson(readFile(fresh))["reward"].kind == JNull
    when not defined(windows):
      let link = work / "link.jsonl"
      createSymlink(fresh, link)
      let before = readFile(fresh)
      observePack(1, 1, 2, 2, 4, 6, 1, 5000, true, 10, link)
      check readFile(fresh) == before
