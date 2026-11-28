import std/[httpclient, asyncdispatch]

proc test() {.async.} =
  var client = newAsyncHttpClient()
  try:
    let resp = await client.get("https://www.r7.com")
    echo "Status: ", resp.code
    let body = await resp.body
    echo "Body length: ", body.len
  except CatchableError as e:
    echo "Error: ", e.msg
  finally:
    client.close()

waitFor test()
