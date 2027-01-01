## Offline static reader for an HTML snapshot supplied by a caller.
## No DNS, HTTP requests, JavaScript, cookies, or rendering.
import std/[htmlparser, xmltree, streams, strutils, uri, json, sets, unicode,
            strtabs]
import sha256

const
  ReaderMaxBody* = 1024 * 1024
  ReaderMaxInput* = 6 * ReaderMaxBody + 8192 # JSON escape expansion
  MaxReaderLinks = 2048
  MaxReaderUrl = 4096

type
  UrlAllowed* = proc(url: string): bool {.closure.}
  ReaderState = object
    text: string
    links, preBlocks, tables: JsonNode
    seen: HashSet[string]
    linkLimit, baseIgnored: bool
    skippedInputs: int

proc readerError*(message: string): JsonNode =
  %*{"schema": "floppy.reader.v1", "ok": false, "error": message,
      "fetch_performed": false}

proc attrCI(node: XmlNode, key: string): string =
  if node.kind == xnElement and node.attrs != nil:
    for k, v in node.attrs.pairs:
      if k.cmpIgnoreCase(key) == 0: return v

proc hasAttr(node: XmlNode, key: string): bool =
  if node.kind == xnElement and node.attrs != nil:
    for k, v in node.attrs.pairs:
      if k.cmpIgnoreCase(key) == 0: return true

proc hidden(n: XmlNode): bool =
  n.kind == xnElement and (n.hasAttr("hidden") or
    n.attrCI("aria-hidden").toLowerAscii == "true")

const
  Omitted = ["script", "style", "template", "noscript", "iframe", "object",
    "embed", "svg", "canvas", "audio", "video", "head", "meta", "link",
    "base", "source", "track", "input", "textarea"]
  InlineSeparated = ["a", "span", "button", "select", "option", "output"]
  Blocks = ["html", "body", "main", "section", "article", "header", "footer",
    "nav", "aside", "div", "p", "h1", "h2", "h3", "h4", "h5", "h6",
    "ul", "ol", "li", "dl", "dt", "dd", "blockquote", "figure",
    "figcaption", "form", "fieldset", "legend", "table", "tr", "caption",
    "details", "summary", "hr", "br", "label"]

proc appendText(dst: var string, value: string) =
  ## Collapse ordinary HTML whitespace; common UI spans/links receive a
  ## soft separator because CSS layout is not interpreted. Exact preformatted blocks are
  ## handled separately; adjacent inline nodes remain adjacent.
  for c in value:
    if c in {' ', '\t', '\r', '\n', '\f'}:
      if dst.len > 0 and dst[^1] notin {' ', '\n'}: dst.add ' '
    else:
      dst.add c

proc boundary(dst: var string) =
  while dst.len > 0 and dst[^1] == ' ': dst.setLen(dst.len - 1)
  if dst.len > 0 and dst[^1] != '\n': dst.add '\n'

proc readable(n: XmlNode): string =
  if n.isNil: return
  case n.kind
  of xnText, xnCData, xnEntity: result = n.text
  of xnElement:
    if n.hidden or n.tag in Omitted: return
    if n.tag == "img":
      result = n.attrCI("alt")
    elif n.tag == "br":
      result = "\n"
    else:
      for child in n: result.add readable(child)
  else: discard

proc resolveLink(href, base: string, allowed: UrlAllowed): string =
  let h = strutils.strip(href)
  if h.len == 0 or h.len > MaxReaderUrl: return
  try:
    let resolved = $combine(parseUri(base), parseUri(h))
    if resolved.len <= MaxReaderUrl and allowed(resolved):
      return resolved
  except CatchableError: discard

proc collectTableRows(n: XmlNode, rows: JsonNode) =
  if n.isNil or n.kind != xnElement or n.hidden: return
  if n.tag == "tr":
    let row = newJArray()
    for child in n:
      if child.kind == xnElement and child.tag in ["td", "th"] and not child.hidden:
        row.add(%*{"text": strutils.strip(readable(child)),
                   "header": child.tag == "th",
                   "rowspan": child.attrCI("rowspan"),
                   "colspan": child.attrCI("colspan")})
    if row.len > 0: rows.add(row)
  elif n.tag in ["table", "thead", "tbody", "tfoot"]:
    for child in n: collectTableRows(child, rows)

proc walk(n: XmlNode, st: var ReaderState, base: string, allowed: UrlAllowed) =
  if n.isNil: return
  case n.kind
  of xnText, xnCData, xnEntity:
    appendText(st.text, n.text)
  of xnElement:
    if n.hidden: return
    let tag = n.tag
    if tag in Omitted:
      if tag in ["input", "textarea"]: inc st.skippedInputs
      return
    if tag == "img":
      let alt = n.attrCI("alt")
      if alt.len > 0: appendText(st.text, " [imagem: " & alt & "] ")
      return
    if tag == "a":
      let link = resolveLink(n.attrCI("href"), base, allowed)
      if link.len > 0 and link notin st.seen:
        if st.links.len < MaxReaderLinks:
          st.seen.incl(link)
          st.links.add(%*{"url": link, "label": strutils.strip(readable(n))})
        else: st.linkLimit = true
    if tag == "pre":
      let exact = readable(n)
      boundary(st.text)
      st.preBlocks.add(%exact)
      st.text.add exact
      # Add a separator without modifying the exact block in pre_blocks.
      if st.text.len > 0 and st.text[^1] != '\n': st.text.add '\n'
      return
    if tag == "table":
      let rows = newJArray()
      collectTableRows(n, rows)
      if rows.len > 0: st.tables.add(rows)
    if tag in Blocks: boundary(st.text)
    elif tag in InlineSeparated: appendText(st.text, " ")
    if tag in ["td", "th"] and st.text.len > 0 and st.text[^1] != '\n':
      st.text.add " | "
    for child in n: walk(child, st, base, allowed)
    if tag in Blocks: boundary(st.text)
    elif tag in InlineSeparated: appendText(st.text, " ")
  else: discard

const
  VoidTags = ["area", "base", "br", "col", "embed", "hr", "img", "input",
              "link", "meta", "param", "source", "track", "wbr"]
  RawOmitted = ["script", "style", "textarea", "iframe", "noembed", "noframes"]

proc tagEnd(s: string, start: int): int =
  var quote = '\0'
  for i in start ..< s.len:
    let c = s[i]
    if quote != '\0':
      if c == quote: quote = '\0'
    elif c in {'"', '\''}: quote = c
    elif c == '>': return i
  -1

proc prepareHtml(s: string, incomplete: var bool): string =
  ## The bundled HTML parser uses an XML lexer. Normalize HTML void
  ## elements and remove omitted raw-text contents before parsing.
  ## Preserve ordinary attributes and text, including preformatted data.
  let lower = s.toLowerAscii
  var i = 0
  while i < s.len:
    if s[i] != '<':
      result.add s[i]
      inc i
      continue
    if lower.continuesWith("<!--", i):
      let stop = lower.find("-->", i + 4)
      if stop < 0:
        incomplete = true
        break
      i = stop + 3
      continue
    var j = i + 1
    if j >= s.len or lower[j] notin {'a'..'z'}:
      result.add s[i]
      inc i
      continue
    while j < s.len and lower[j] in {'a'..'z', '0'..'9', '-', ':'}: inc j
    if j >= s.len or s[j] notin {' ', '\t', '\r', '\n', '/', '>'}:
      result.add s[i]
      inc i
      continue
    let name = lower[i+1 ..< j]
    let ending = tagEnd(s, j)
    if ending < 0:
      incomplete = true
      result.add s[i .. ^1]
      break
    if name in RawOmitted:
      if name == "textarea": result.add "<textarea></textarea>"
      let needle = "</" & name
      var stop = lower.find(needle, ending + 1)
      while stop >= 0:
        let after = stop + needle.len
        if after < s.len and s[after] in {' ', '\t', '\r', '\n', '>', '/'}: break
        stop = lower.find(needle, stop + 1)
      if stop < 0:
        incomplete = true
        break
      let closeEnd = tagEnd(s, stop + needle.len)
      if closeEnd < 0:
        incomplete = true
        break
      i = closeEnd + 1
      continue
    if name in VoidTags:
      var last = ending - 1
      while last >= j and s[last] in {' ', '\t', '\r', '\n'}: dec last
      result.add s[i ..< ending]
      if last < j or s[last] != '/': result.add '/'
      result.add '>'
    else:
      result.add s[i .. ending]
    i = ending + 1

proc readSnapshot*(input: JsonNode, allowed: UrlAllowed): JsonNode =
  if input.isNil or input.kind != JObject:
    return readerError("expected a JSON object")
  if not input.hasKey("url") or input["url"].kind != JString or
      not input.hasKey("body") or input["body"].kind != JString or
      not input.hasKey("content_type") or input["content_type"].kind != JString:
    return readerError("url, content_type and body are required strings")
  let url = input["url"].getStr
  let body = input["body"].getStr
  if url.len > MaxReaderUrl or not allowed(url):
    return readerError("invalid public source URL")
  if body.len > ReaderMaxBody: return readerError("body exceeds 1 MiB")
  if validateUtf8(body) != -1:
    return readerError("body must be valid UTF-8")
  var httpStatus = newJNull()
  if input.hasKey("http_status") and input["http_status"].kind != JNull:
    if input["http_status"].kind != JInt:
      return readerError("http_status must be an integer or null")
    let code = input["http_status"].getInt
    if code < 200 or code >= 300:
      result = readerError("source HTTP status is not successful")
      result["http_status"] = %code
      result["source_url"] = %url
      return
    httpStatus = %code
  let mime = strutils.strip(input["content_type"].getStr.split(';')[0]).toLowerAscii
  if mime notin ["text/html", "application/xhtml+xml", "text/plain"]:
    return readerError("unsupported content type")
  var st = ReaderState(links: newJArray(), preBlocks: newJArray(),
    tables: newJArray(), seen: initHashSet[string]())
  var title = ""
  var errors: seq[string]
  var incomplete = false
  var linkBase = url
  if mime == "text/plain":
    st.text = body
  else:
    let doc = parseHtml(newStringStream(prepareHtml(body, incomplete)), "snapshot", errors)
    if doc.isNil: return readerError("empty document")
    let titles = doc.findAll("title")
    if titles.len > 0: title = strutils.strip(readable(titles[0]))
    let bases = doc.findAll("base")
    if bases.len > 0:
      let candidate = resolveLink(bases[0].attrCI("href"), url, allowed)
      if candidate.len > 0: linkBase = candidate
      else: st.baseIgnored = true
    let bodies = doc.findAll("body")
    if bodies.len > 0: walk(bodies[0], st, linkBase, allowed)
    else: walk(doc, st, linkBase, allowed)
  %*{"schema": "floppy.reader.v1", "ok": true, "fetch_performed": false,
    "source_url": url, "http_status": httpStatus, "content_type": mime,
    "link_base": linkBase, "base_ignored": st.baseIgnored, "title": title,
    "source_bytes": body.len, "source_sha256": computeSHA256(body),
    "parser_error_count": errors.len, "preprocess_incomplete": incomplete,
    "links_truncated": st.linkLimit, "omitted_input_controls": st.skippedInputs,
    "text": st.text, "links": st.links, "pre_blocks": st.preBlocks,
    "tables": st.tables}

proc readBounded*(f: File): string =
  var buffer: array[8192, char]
  while true:
    let n = f.readBuffer(addr buffer[0], buffer.len)
    if n <= 0: break
    if result.len + n > ReaderMaxInput:
      raise newException(ValueError, "reader input exceeds limit")
    let old = result.len
    result.setLen(old + n)
    copyMem(addr result[old], addr buffer[0], n)
