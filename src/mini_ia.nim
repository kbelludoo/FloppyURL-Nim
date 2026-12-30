## Mini IA especialista somente do FloppyURL: nao conversa, nao
## sabe do mundo. Ajusta o nivel de miniaturizacao e o timeout do
## SOCKS5 a partir de medidas do proprio programa, dentro de
## limite com numero. Pesos ternarios -1/0/+1 (1,58 bit, estilo
## BitNet), empacotados 5 por byte; inferencia e soma/subtracao.
import std/math

const Entradas = 5
const Saidas = 2

type
  MedidasFloppy* = object
    tamanhoPaginaBytes*: int
    reducaoAnteriorPct*: float  ## 0..100; 0 = sem historico
    latenciaMs*: int
    errosRecentes*: int
    bandaKbps*: int             ## 0 = desconhecida
  AjusteFloppy* = object
    nivelMiniaturizacao*: int   ## 0 leve .. 3 extremo (clamp)
    timeoutSocksMs*: int        ## 2000..10000 (clamp)
  MiniIaFloppy* = object
    pesos*: array[Saidas, array[Entradas, int]]

proc novaMiniIaFloppy*(): MiniIaFloppy =
  ## Linha 0 = nivel, linha 1 = timeout.
  ## Colunas: tamanho, reducao anterior, latencia, erros, banda.
  result.pesos = [[1, -1, 1, 0, -1],
                  [1, 0, 1, 1, -1]]

proc normalizar(m: MedidasFloppy): array[Entradas, float] =
  result[0] = clamp(m.tamanhoPaginaBytes.float / 500_000.0, 0.0, 1.0)
  result[1] = clamp(m.reducaoAnteriorPct / 100.0, 0.0, 1.0)
  result[2] = clamp(m.latenciaMs.float / 3_000.0, 0.0, 1.0)
  result[3] = clamp(m.errosRecentes.float / 5.0, 0.0, 1.0)
  result[4] = if m.bandaKbps <= 0: 0.5
              else: clamp(m.bandaKbps.float / 10_000.0, 0.0, 1.0)

proc pontuar(ia: MiniIaFloppy, saida: int,
             x: array[Entradas, float]): float =
  for i in 0 ..< Entradas:
    case ia.pesos[saida][i]
    of 1: result += x[i]
    of -1: result -= x[i]
    else: discard

proc ajustar*(ia: MiniIaFloppy, m: MedidasFloppy): AjusteFloppy =
  let x = normalizar(m)
  result.nivelMiniaturizacao =
    clamp(1 + int(round(pontuar(ia, 0, x) + 0.5)), 0, 3)
  result.timeoutSocksMs =
    clamp(5_000 + int(round((pontuar(ia, 1, x) + 0.5) * 1_500.0)),
          2_000, 10_000)

proc aprender*(ia: var MiniIaFloppy, m: MedidasFloppy, saida: int,
               funcionou: bool) =
  ## Resultado do uso move peso ternario um passo, sempre -1..+1.
  if saida < 0 or saida >= Saidas: return
  let x = normalizar(m)
  let passo = if funcionou: 1 else: -1
  for i in 0 ..< Entradas:
    if x[i] >= 0.5:
      ia.pesos[saida][i] = clamp(ia.pesos[saida][i] + passo, -1, 1)

proc empacotarTernario*(pesos: openArray[int]): seq[byte] =
  var i = 0
  while i < pesos.len:
    var valor = 0
    var potencia = 1
    for j in 0 ..< 5:
      if i + j < pesos.len:
        valor += (clamp(pesos[i + j], -1, 1) + 1) * potencia
      potencia *= 3
    result.add(byte(valor))
    i += 5

proc desempacotarTernario*(bytes: openArray[byte],
                           quantidade: int): seq[int] =
  for b in bytes:
    var valor = int(b)
    for _ in 0 ..< 5:
      if result.len >= quantidade: return
      result.add(valor mod 3 - 1)
      valor = valor div 3

proc pesosEmpacotados*(ia: MiniIaFloppy): seq[byte] =
  var todos: seq[int]
  for s in 0 ..< Saidas:
    for i in 0 ..< Entradas: todos.add(ia.pesos[s][i])
  empacotarTernario(todos)
