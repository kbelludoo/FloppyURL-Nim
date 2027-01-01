## Tranca do modo dono do PocketTube (decisao do usuario, 2026-12-31):
## visitante usa busca/fotos/player oficial SEM a conta dele; so quem
## entra com a senha do dono ouve o audio economico extraido com os
## cookies Premium. Senha guardada so como hash com salt (SHA-256
## iterado), arquivo privado 600 fora de repo/log. Primeiro acesso por
## token de uso unico gerado no servidor (-tube-setup-token): ele digita
## a senha que quer (pode ser a geral dele) e Muse nunca ve o valor.
## Sessao curta no navegador, tentativas erradas limitadas.

import std/[os, strutils, tables, times]
import sha256

const
  SessionSec = 12 * 3600
  SetupSec = 24 * 3600
  MaxFails = 5
  LockSec = 15 * 60
  HashRounds = 100_000

var sessions {.threadvar.}: Table[string, int64]
var failCount {.threadvar.}: int
var lockedUntil {.threadvar.}: int64

proc authDir*(): string =
  let env = getEnv("FLOPPY_AUTH_DIR", "")
  if env.len > 0: return env
  getHomeDir() / ".config" / "floppyurl"

proc passwordFile*(): string = authDir() / "pockettube-senha.txt"
proc setupFile*(): string = authDir() / "pockettube-setup.txt"

proc randomHex*(bytes: int): string =
  var f: File
  if not open(f, "/dev/urandom", fmRead):
    return ""
  var buf = newString(bytes)
  let n = readBuffer(f, addr buf[0], bytes)
  close(f)
  if n != bytes: return ""
  const hexChars = "0123456789abcdef"
  result = newString(bytes * 2)
  for i in 0 ..< bytes:
    result[i * 2] = hexChars[int(uint8(buf[i]) shr 4)]
    result[i * 2 + 1] = hexChars[int(uint8(buf[i]) and 0x0f)]

proc hashPassword*(salt, password: string): string =
  result = computeSHA256(salt & ":" & password)
  for _ in 1 ..< HashRounds:
    result = computeSHA256(result & ":" & salt)

proc constTimeEq(a, b: string): bool =
  if a.len != b.len: return false
  var diff = 0
  for i in 0 ..< a.len:
    diff = diff or (int(a[i]) xor int(b[i]))
  diff == 0

proc writePrivate(path, content: string): bool =
  try:
    createDir(authDir())
    setFilePermissions(authDir(), {fpUserRead, fpUserWrite, fpUserExec})
    writeFile(path, content)
    setFilePermissions(path, {fpUserRead, fpUserWrite})
    true
  except CatchableError:
    false

proc passwordDefined*(): bool =
  fileExists(passwordFile()) and getFileSize(passwordFile()) > 0

proc makeSetupToken*(): string =
  ## Token de primeiro acesso (uso unico, 24 h). No disco fica so o
  ## hash com validade; o valor sai uma vez para o dono.
  result = randomHex(32)
  if result.len == 0: return ""
  let expiry = getTime().toUnix() + SetupSec
  if not writePrivate(setupFile(),
      computeSHA256(result) & ":" & $expiry & "\n"):
    return ""

proc definePassword*(token, password: string): (bool, string) =
  if password.len < 6:
    return (false, "senha curta demais (minimo 6 caracteres)")
  if password.len > 200:
    return (false, "senha longa demais")
  var stored = ""
  try: stored = readFile(setupFile()).strip()
  except CatchableError: discard
  let parts = stored.split(':')
  if parts.len != 2:
    return (false, "link de primeiro acesso invalido ou ja usado")
  var expiry: int64 = 0
  try: expiry = parseInt(parts[1])
  except CatchableError: discard
  if getTime().toUnix() > expiry:
    removeFile(setupFile())
    return (false, "link de primeiro acesso vencido; peca outro")
  if not constTimeEq(computeSHA256(token), parts[0]):
    return (false, "link de primeiro acesso invalido ou ja usado")
  let salt = randomHex(16)
  if salt.len == 0:
    return (false, "falha interna ao guardar a senha")
  if not writePrivate(passwordFile(),
      salt & ":" & hashPassword(salt, password) & "\n"):
    return (false, "falha interna ao guardar a senha")
  removeFile(setupFile()) # uso unico: queimou
  (true, "")

proc checkPassword*(password: string): (bool, string) =
  ## (ok, motivo). Erros repetidos travam por 15 minutos.
  let nowSec = getTime().toUnix()
  if nowSec < lockedUntil:
    return (false, "muitas tentativas erradas; espere alguns minutos")
  if not passwordDefined():
    return (false, "senha do dono ainda nao foi definida")
  var stored = ""
  try: stored = readFile(passwordFile()).strip()
  except CatchableError: discard
  let parts = stored.split(':')
  if parts.len != 2:
    return (false, "senha do dono ainda nao foi definida")
  if constTimeEq(hashPassword(parts[0], password), parts[1]):
    failCount = 0
    return (true, "")
  failCount += 1
  if failCount >= MaxFails:
    lockedUntil = nowSec + LockSec
    failCount = 0
  (false, "senha errada")

proc newSession*(): string =
  result = randomHex(32)
  if result.len > 0:
    sessions[result] = getTime().toUnix() + SessionSec

proc sessionValid*(token: string): bool =
  if token.len == 0 or not sessions.hasKey(token): return false
  if getTime().toUnix() > sessions[token]:
    sessions.del(token)
    return false
  true

proc dropSession*(token: string) =
  sessions.del(token)

proc sessionFromCookie*(cookieHeader: string): string =
  for part in cookieHeader.split(';'):
    let p = part.strip()
    if p.startsWith("tube_sessao="):
      return p["tube_sessao=".len .. ^1].strip()
  ""
