## SOCKS5 Egress Client in pure Nim (RFC 1928)
## Zero external dependencies. Enables Multi-IP Egress Rotation.

import std/net

type
  Socks5Client* = object
    proxyHost*: string
    proxyPort*: Port

proc initSocks5Client*(proxyHost: string = "127.0.0.1", proxyPort: int = 1080): Socks5Client =
  Socks5Client(proxyHost: proxyHost, proxyPort: Port(proxyPort))

## Connects to targetHost:targetPort via SOCKS5 proxy
proc dialThroughProxy*(client: Socks5Client, targetHost: string, targetPort: int, timeoutMs: int = 5000): Socket =
  var sock = newSocket()
  sock.connect(client.proxyHost, client.proxyPort, timeout = timeoutMs)

  # 1. Greeting: Version 5, 1 Method, No Authentication (0x00)
  var greet = [5'u8, 1'u8, 0'u8]
  discard sock.send(addr greet[0], greet.len)

  var resp: array[2, uint8]
  let rec1 = sock.recv(addr resp[0], 2)
  if rec1 != 2 or resp[0] != 5'u8 or resp[1] != 0'u8:
    sock.close()
    raise newException(IOError, "SOCKS5 proxy authentication negotiation failed")

  # 2. Connection Request: VER 5, CMD 1 (CONNECT), RSV 0, ATYP 3 (Domain Name)
  var req: seq[uint8] = @[5'u8, 1'u8, 0'u8, 3'u8]
  req.add(uint8(targetHost.len))
  for c in targetHost:
    req.add(uint8(c))
  
  let p16 = uint16(targetPort)
  req.add(uint8((p16 shr 8) and 0xff))
  req.add(uint8(p16 and 0xff))

  discard sock.send(addr req[0], req.len)

  # 3. Connection Response: 4 bytes header + bound address
  var connResp: array[4, uint8]
  let rec2 = sock.recv(addr connResp[0], 4)
  if rec2 != 4 or connResp[0] != 5'u8 or connResp[1] != 0'u8:
    sock.close()
    raise newException(IOError, "SOCKS5 connection establishment failed (REP != 0)")

  # Discard bound address
  case connResp[3]:
  of 1'u8: # IPv4 (4 bytes) + Port (2 bytes)
    var dummy: array[6, uint8]
    discard sock.recv(addr dummy[0], 6)
  of 3'u8: # Domain name
    var dLen: array[1, uint8]
    discard sock.recv(addr dLen[0], 1)
    var dummy = newSeq[uint8](int(dLen[0]) + 2)
    discard sock.recv(addr dummy[0], dummy.len)
  of 4'u8: # IPv6 (16 bytes) + Port (2 bytes)
    var dummy: array[18, uint8]
    discard sock.recv(addr dummy[0], 18)
  else:
    discard

  return sock
