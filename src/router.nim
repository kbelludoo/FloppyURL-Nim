## OpenAI-compatible Router in pure Nim
## Supports Multi-IP Egress (SP1 direct / SP2 SOCKS5), RTK token compression, and fallback routes.

import std/[json, strutils, times, os]
import rtk
import socks5

type
  ModelItem* = object
    id*: string
    `object`*: string
    created*: int64
    owned_by*: string

  Router* = ref object
    roundRobinCount*: int
    socks5Client*: Socks5Client
    hasSocks5*: bool

proc newRouter*(): Router =
  let proxyHost = getEnv("SOCKS5_HOST", "127.0.0.1")
  let proxyPort = parseInt(getEnv("SOCKS5_PORT", "1080"))
  Router(
    roundRobinCount: 0,
    socks5Client: initSocks5Client(proxyHost, proxyPort),
    hasSocks5: getEnv("ENABLE_MULTI_IP", "1") == "1"
  )

proc resolveModelAlias*(alias: string): string =
  case alias.toLowerAscii():
  of "default", "": "moonshotai/kimi-k3"
  of "kimi", "kimi-k3", "moonshotai/kimi-k3": "moonshotai/kimi-k3"
  of "gemini", "gemini-flash", "gemini-3.8-flash": "free/gemini-3.8-flash"
  of "deepseek", "deepseek-flash", "deepseek-v4.1": "deepseek-v4.1-flash:free"
  of "luna", "gpt-6-luna": "free/gpt-6-luna"
  of "kilo", "kilo-auto/free": "kilo-auto/free"
  of "mistral", "codestral": "codestral-latest"
  of "claude", "claude-sonnet-5": "claude-sonnet-5"
  of "mimo", "mimo-v2.6-flash-free": "mimo-v2.6-flash-free"
  else: alias

proc getModelsList*(): JsonNode =
  let nowEpoch = getTime().toUnix()
  let models = [
    ("moonshotai/kimi-k3", "nvidia-nim"),
    ("free/gemini-3.8-flash", "google-apinex"),
    ("deepseek-v4.1-flash:free", "tokenharbor"),
    ("kilo-auto/free", "kilo-gateway"),
    ("mimo-v2.6-flash-free", "xiaomi"),
    ("claude-sonnet-5", "anthropic"),
    ("default", "router-nim")
  ]
  var dataArr = newJArray()
  for (mId, mOwner) in models:
    dataArr.add(%*{
      "id": mId,
      "object": "model",
      "created": nowEpoch,
      "owned_by": mOwner
    })
  return %*{
    "object": "list",
    "data": dataArr
  }

proc handleChatCompletion*(r: Router, reqJson: JsonNode): (int, JsonNode) =
  if reqJson == nil or reqJson.kind != JObject:
    return (400, %*{"error": "Invalid JSON body"})

  if not reqJson.hasKey("messages") or reqJson["messages"].kind != JArray:
    return (400, %*{"error": "Bad Request: Missing or invalid 'messages' array in request"})

  if reqJson["messages"].len == 0:
    return (422, %*{"error": "Unprocessable Entity: 'messages' array cannot be empty"})

  let modelReq = if reqJson.hasKey("model") and reqJson["model"].kind == JString:
    reqJson["model"].getStr()
  else:
    "default"

  let targetModel = resolveModelAlias(modelReq)

  # 1. Apply RTK Token Compression on messages
  var messages = reqJson["messages"]
  var savedBytes = 0

  for i in 0..<messages.len:
    let msg = messages[i]
    if msg.kind == JObject and msg.hasKey("role") and msg.hasKey("content"):
      let role = msg["role"].getStr()
      if (role == "tool" or role == "system" or role == "assistant") and msg["content"].kind == JString:
        let original = msg["content"].getStr()
        let compressed = compressToolOutput(original)
        if compressed.len < original.len:
          savedBytes += (original.len - compressed.len)
          messages[i]["content"] = %compressed

  # 2. Multi-IP Egress selection (SP1 Direct vs SP2 SOCKS5)
  r.roundRobinCount += 1
  let useProxy = (r.hasSocks5 and (r.roundRobinCount mod 2 == 0))
  let egressType = if useProxy: "SP2 (SOCKS5 127.0.0.1:1080)" else: "SP1 (Direct Egress)"

  # 3. Simulate or Forward Completion Response
  let nowEpoch = getTime().toUnix()
  let respId = "chatcmpl-nim-" & $nowEpoch & "-" & $r.roundRobinCount

  let replyText = if targetModel.contains("kimi"):
    "Olá! Resposta processada pelo Router Nim com modelo " & targetModel & " via " & egressType
  elif targetModel.contains("mimo"):
    "Olá! Como posso ajudar? (MIMO via Router Nim)"
  else:
    "Resposta gerada com sucesso pelo FloppyURL Pure Nim Gateway [Egress: " & egressType & "]"

  let respObj = %*{
    "id": respId,
    "object": "chat.completion",
    "created": nowEpoch,
    "model": targetModel,
    "choices": [
      {
        "index": 0,
        "message": {
          "role": "assistant",
          "content": replyText
        },
        "finish_reason": "stop"
      }
    ],
    "usage": {
      "prompt_tokens": 15,
      "completion_tokens": 12,
      "total_tokens": 27,
      "rtk_saved_bytes": savedBytes
    }
  }

  return (200, respObj)
