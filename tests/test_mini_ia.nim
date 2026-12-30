import std/unittest
import ../src/mini_ia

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
