## Testes da tranca do modo dono do PocketTube (src/tubeauth.nim).
## Rodar: nim r -d:release -d:ssl --mm:orc tests/test_tubeauth.nim
## Usa pasta temporaria via FLOPPY_AUTH_DIR: nao toca em senha real.

import std/[os, strutils]

let tmpDir = getTempDir() / ("floppy-tubeauth-test-" & $getCurrentProcessId())
removeDir(tmpDir)
createDir(tmpDir)
putEnv("FLOPPY_AUTH_DIR", tmpDir)

import ../src/tubeauth

var passed = 0
var failed = 0

proc check(name: string, cond: bool) =
  if cond:
    passed += 1
    echo "[OK] ", name
  else:
    failed += 1
    echo "[FALHOU] ", name

# --- sessao ---
let sess = newSession()
check("sessao gerada com 64 hex", sess.len == 64)
check("sessao valida", sessionValid(sess))
check("sessao vazia invalida", not sessionValid(""))
check("sessao inventada invalida", not sessionValid("0".repeat(64)))
dropSession(sess)
check("sessao derrubada no logout", not sessionValid(sess))

# --- cookie ---
check("cookie extraido",
  sessionFromCookie("outro=1; tube_sessao=abc123; tema=escuro") == "abc123")
check("cookie ausente devolve vazio", sessionFromCookie("outro=1") == "")
check("header vazio devolve vazio", sessionFromCookie("") == "")

# --- primeiro acesso ---
check("senha nao definida no comeco", not passwordDefined())
let (okSemSenha, _) = checkPassword("qualquer-coisa")
check("login sem senha definida recusado", not okSemSenha)

let token = makeSetupToken()
check("token de primeiro acesso gerado", token.len == 64)
let (okTokenErrado, _) = definePassword("f".repeat(64), "senha-de-teste-123")
check("token errado recusado", not okTokenErrado)
check("senha curta recusada", not definePassword(token, "curta")[0])
let (okDef, _) = definePassword(token, "senha-de-teste-123")
check("senha definida com token certo", okDef)
check("senha consta como definida", passwordDefined())
let (okReuso, _) = definePassword(token, "outra-senha-456")
check("token de uso unico nao reutiliza", not okReuso)

# --- senha certa e errada ---
let (okCerta, _) = checkPassword("senha-de-teste-123")
check("senha certa aceita", okCerta)
let (okErrada, _) = checkPassword("senha-errada")
check("senha errada recusada", not okErrada)
let (okCerta2, _) = checkPassword("senha-de-teste-123")
check("senha certa segue aceita apos 1 erro", okCerta2)

# --- arquivo guardado nao contem a senha ---
let stored = readFile(passwordFile())
check("arquivo guarda so salt:hash", stored.strip().split(':').len == 2)
check("senha nao aparece no arquivo", "senha-de-teste-123" notin stored)

removeDir(tmpDir)
echo "RESULTADO: ", passed, " passaram, ", failed, " falharam"
if failed > 0: quit(1)
