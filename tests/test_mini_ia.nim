import std/[unittest, os, strutils]
import ../src/mini_ia
import ../src/packager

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
  test "loop ligado: packHTML grava log e retomada le":
    let dir = getTempDir() / "mini_ia_loop_floppy"
    createDir(dir)
    removeFile(dir / "mini_ia.log")
    let cwd = getCurrentDir()
    setCurrentDir(dir)
    var html = "<html><body>"
    for i in 0 ..< 20000: html.add("<!-- comentario longo para remover -->   <p>   texto   repetido   </p>   ")
    html.add("</body></html>")
    let res = packHTML(html, "https://example.com/")
    setCurrentDir(cwd)
    check res.status == "success"
    let conteudo = readFile(dir / "mini_ia.log")
    check conteudo.contains("ajuste=0")
    check conteudo.contains("resultado=bom")
    check carregarMiniIaFloppy(dir / "mini_ia.log").pesos.len == 2
    removeFile(dir / "mini_ia.log")
