import std/[os, times, json, osproc, strutils, algorithm]

proc getRoundsDir(): string =
  result = "rounds"
  if not dirExists(result):
    createDir(result)

proc getCurrentRoundDirs(): (string, string, string) =
  let rDir = getRoundsDir()
  var existing: seq[string] = @[]
  for kind, path in walkDir(rDir):
    if kind == pcDir and extractFilename(path).startsWith("round-"):
      existing.add(extractFilename(path))
  
  var curName = "round-01"
  if existing.len > 0:
    existing.sort()
    curName = existing[^1]

  let curDir = rDir / curName
  let evDir = curDir / "evidence"
  let outDir = evDir / "outputs"
  createDir(outDir)
  return (curDir, evDir, outDir)

proc main() =
  let (curDir, evDir, outDir) = getCurrentRoundDirs()
  echo "[*] Protocolo do Corretor Cego: Coletando evidencias para ", extractFilename(curDir)

  let startTime = cpuTime()
  let logFile = evDir / "run.log"
  let metricsFile = evDir / "metrics.json"

  # Executa bateria de testes ou binario se existir
  var exitCode = 0
  var logContent = ""

  let testRunner = "tests" / "test_main.nim"
  if fileExists(testRunner):
    echo "[*] Executando tests/test_main.nim com --mm:orc --opt:size..."
    let (output, code) = execCmdEx("nim r -d:release --opt:size --mm:orc " & testRunner & " " & outDir)
    exitCode = code
    logContent = output
  else:
    logContent = "Nenhum runner em tests/test_main.nim. Evidencias prontas em outputs/.\n"

  writeFile(logFile, logContent)

  let duration = cpuTime() - startTime
  var metrics = %*{
    "timestamp": $now(),
    "round": extractFilename(curDir),
    "execution_time_seconds": duration,
    "exit_code": exitCode,
    "has_outputs": dirExists(outDir)
  }

  let summaryPath = outDir / "metrics_summary.json"
  if fileExists(summaryPath):
    try:
      let sumJson = parseFile(summaryPath)
      for k, v in sumJson.pairs:
        metrics[k] = v
    except CatchableError:
      discard

  writeFile(metricsFile, pretty(metrics, 2))
  echo "[OK] Evidencias geradas com sucesso em: ", evDir
  echo "     Metricas: ", metricsFile
  echo "     Logs:     ", logFile

when isMainModule:
  main()
