## Offline static reader for an HTML snapshot supplied by a caller.
## No DNS, HTTP requests, JavaScript, cookies, or rendering.
import std/[htmlparser, xmltree, streams, strutils, uri, json, sets, unicode,
            strtabs, parsecsv, xmlparser]
import sha256
import agent_reader

const
  ReaderMaxBody* = 1024 * 1024
  ReaderMaxInput* = 6 * ReaderMaxBody + 8192 # JSON escape expansion
  MaxReaderLinks = 2048
  MaxReaderUrl = 4096

type
  UrlAllowed* = proc(url: string): bool {.closure.}
  ReaderState = object
    text: string
    links, preBlocks, tables, declared: JsonNode
    seen: HashSet[string]
    linkLimit, baseIgnored, declaredLimit: bool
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
  if h.len == 0 or h.len > MaxReaderUrl or '{' in h or '}' in h: return
  try:
    let resolved = $combine(parseUri(base), parseUri(h))
    if resolved.len <= MaxReaderUrl and allowed(resolved):
      return resolved
  except CatchableError: discard

proc addReaderLink(st: var ReaderState, href, label, base: string,
                   allowed: UrlAllowed) =
  let link = resolveLink(href, base, allowed)
  if link.len == 0 or link in st.seen: return
  if st.links.len < MaxReaderLinks:
    st.seen.incl(link)
    st.links.add(%*{"url": link, "label": strutils.strip(label)})
  else: st.linkLimit = true

proc collectDeclared(n: XmlNode, st: var ReaderState, base: string,
                     allowed: UrlAllowed) =
  if n.isNil or n.kind != xnElement or n.hidden: return
  let tag = n.tag
  var kind, href, rel, methodName: string
  case tag
  of "link":
    rel = n.attrCI("rel").toLowerAscii
    href = n.attrCI("href")
    if rel in ["canonical", "alternate", "next", "prev", "previous", "sitemap", "search"]:
      kind = "document_relation"
    else: kind = "resource"
  of "script": kind = "script_resource"; href = n.attrCI("src")
  of "iframe": kind = "frame_resource"; href = n.attrCI("src")
  of "img", "source", "audio", "video": kind = "media_resource"; href = n.attrCI("src")
  of "form":
    kind = "form_path"
    href = n.attrCI("action")
    methodName = n.attrCI("method").toUpperAscii
    if methodName.len == 0: methodName = "GET"
  else: discard
  if kind.len > 0 and href.len > 0:
    let link = resolveLink(href, base, allowed)
    if link.len > 0:
      if st.declared.len < 128:
        st.declared.add(%*{"kind":kind,"url":link,"path":parseUri(link).path,
          "rel":rel,"method":methodName,"label":n.attrCI("title"),
          "follow_automatically":false})
      else: st.declaredLimit = true
  if tag in ["script", "style", "template", "iframe", "textarea"]: return
  for child in n: collectDeclared(child, st, base, allowed)

proc collectPreLinks(n: XmlNode, st: var ReaderState, base: string,
                     allowed: UrlAllowed) =
  if n.isNil or n.kind != xnElement or n.hidden or n.tag in Omitted: return
  if n.tag == "a":
    addReaderLink(st, n.attrCI("href"), readable(n), base, allowed)
  for child in n: collectPreLinks(child, st, base, allowed)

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
      addReaderLink(st, n.attrCI("href"), readable(n), base, allowed)
    if tag == "pre":
      collectPreLinks(n, st, base, allowed)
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
      if name in ["script", "iframe"]:
        result.add s[i .. ending]
        result.add "</" & name & ">"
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

proc collectAbsolute(s: string, st: var ReaderState, base: string,
                     allowed: UrlAllowed) =
  ## Conservative candidate extraction from plain/Markdown text. The body
  ## is preserved exactly; these candidates are not canonical citations.
  var i = 0
  while i < s.len:
    if s.continuesWith("https://", i) or s.continuesWith("http://", i):
      let start = i
      while i < s.len and s[i] notin {char(9), char(10), char(13), char(32),
          char(34), char(39), char(60), char(62), char(91), char(93), char(96)}:
        inc i
      var link = s[start ..< i]
      while link.len > 0 and link[^1] in {'.', ',', ';'}:
        link.setLen(link.len - 1)
      while link.endsWith(")") and link.count(')') > link.count('('):
        link.setLen(link.len - 1)
      addReaderLink(st, link, "", base, allowed)
    else: inc i

proc collectMarkdown(s: string, st: var ReaderState, base: string,
                     allowed: UrlAllowed) =
  ## Simple inline Markdown links; no evaluation of HTML or code.
  var i = 0
  while i < s.len:
    let bracket = s.find('[', i)
    if bracket < 0: break
    let close = s.find("](", bracket + 1)
    if close < 0: break
    if close - bracket > 512 or '\n' in s[bracket .. close]:
      i = bracket + 1
      continue
    let endPos = s.find(')', close + 2)
    if endPos < 0: break
    let href = strutils.strip(s[close + 2 ..< endPos])
    if href.len <= MaxReaderUrl and href.len > 0 and
        href.find({' ', '\t', '\r', '\n', '"', '\''}) < 0 and
        (bracket == 0 or s[bracket-1] != '!'):
      addReaderLink(st, href, s[bracket+1 ..< close], base, allowed)
    i = endPos + 1

proc collectJson(n: JsonNode, st: var ReaderState, base: string,
                 allowed: UrlAllowed, depth: int, limited: var bool) =
  if depth > 128:
    limited = true
    return
  case n.kind
  of JString:
    let s = n.getStr
    if s.startsWith("https://") or s.startsWith("http://"):
      addReaderLink(st, s, "", base, allowed)
  of JArray:
    for child in n: collectJson(child, st, base, allowed, depth+1, limited)
  of JObject:
    for _, child in n: collectJson(child, st, base, allowed, depth+1, limited)
  else: discard

proc localTag(tag: string): string =
  let p = tag.rfind(':')
  if p >= 0: tag[p+1 .. ^1].toLowerAscii else: tag.toLowerAscii

proc utf8Prefix(s: string, limit: int): string =
  if s.len <= limit: return s
  var n = limit
  while n > 0 and (ord(s[n]) and 0xC0) == 0x80: dec n
  s[0 ..< n]

proc directText(n: XmlNode, tag: string): string =
  for child in n:
    if child.kind == xnElement and localTag(child.tag) == tag:
      return strutils.strip(child.innerText)

proc feedEntry(n: XmlNode, base: string, allowed: UrlAllowed): JsonNode =
  let title = utf8Prefix(directText(n, "title"), 512)
  var link = ""
  for child in n:
    if child.kind == xnElement and localTag(child.tag) == "link":
      let rel = child.attrCI("rel")
      if rel.len > 0 and rel != "alternate": continue
      let href = child.attrCI("href")
      link = resolveLink(if href.len > 0: href else: child.innerText,
                         base, allowed)
      if link.len > 0: break
  var date = directText(n, "pubdate")
  if date.len == 0: date = directText(n, "updated")
  if date.len == 0: date = directText(n, "published")
  %*{"title": title, "url": link, "date": utf8Prefix(date, 128)}

proc collectXml(n: XmlNode, st: var ReaderState, base: string,
                allowed: UrlAllowed, items: var int, index: JsonNode, depth: int) =
  if n.isNil or n.kind != xnElement or depth > 512: return
  let tag = localTag(n.tag)
  if tag in ["item", "entry"]:
    inc items
    if index.len < 100: index.add(feedEntry(n, base, allowed))
  if tag in ["link", "url", "uri", "guid"]:
    let href = n.attrCI("href")
    if href.len > 0: addReaderLink(st, href, "", base, allowed)
    else:
      let value = strutils.strip(n.innerText)
      if value.startsWith("http://") or value.startsWith("https://"):
        addReaderLink(st, value, "", base, allowed)
  for child in n: collectXml(child, st, base, allowed, items, index, depth+1)

proc mimeFormat(mime: string): string =
  if mime in ["text/html", "application/xhtml+xml"]: "html"
  elif mime in ["text/plain", "text/markdown"]: "text"
  elif mime == "application/json" or mime.endsWith("+json"): "json"
  elif mime in ["text/csv", "application/csv"]: "csv"
  elif mime in ["text/xml", "application/xml", "application/rss+xml", "application/atom+xml"]: "xml"
  else: ""

proc handlerFor(mime: string): string =
  if mime == "application/pdf": "document_extractor"
  elif mime.startsWith("image/"): "image_viewer"
  elif mime.startsWith("audio/") or mime.startsWith("video/"): "media_viewer"
  else: "supported_connector_or_browser"

proc readSnapshot*(input: JsonNode, allowed: UrlAllowed): JsonNode =
  if input.isNil or input.kind != JObject:
    return readerError("expected a JSON object")
  if not input.hasKey("url") or input["url"].kind != JString or
      not input.hasKey("body") or input["body"].kind != JString or
      not input.hasKey("content_type") or input["content_type"].kind != JString:
    return readerError("url, content_type and body are required strings")
  let view = if input.hasKey("view") and input["view"].kind == JString:
               input["view"].getStr else: "full"
  if (input.hasKey("view") and input["view"].kind != JString) or
      view notin ["full", "navigation", "answer"]:
    return readerError("view must be full, navigation or answer")
  var query = ""
  if view == "answer":
    if not input.hasKey("query") or input["query"].kind != JString:
      return readerError("answer view requires a query")
    query = input["query"].getStr
    if queryTerms(query).len == 0:
      return readerError("query must contain 1–24 searchable terms, maximum 256 bytes")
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
  let format = mimeFormat(mime)
  if format.len == 0:
    result = readerError("unsupported content type")
    result["content_type"] = %mime
    result["requires_handler"] = %handlerFor(mime)
    return
  var upstream = newJNull()
  if input.hasKey("original_content_type"):
    if input["original_content_type"].kind != JString or
        input["original_content_type"].getStr.len > 128 or format != "text":
      return readerError("original_content_type requires a text representation")
    upstream = %input["original_content_type"].getStr
  var st = ReaderState(links: newJArray(), preBlocks: newJArray(),
    tables: newJArray(), declared: newJArray(), seen: initHashSet[string]())
  var title = ""
  var errors: seq[string]
  var incomplete = false
  var linkBase = url
  var metadata = newJObject()
  var csvEvidence: CsvEvidenceState
  case format
  of "text":
    st.text = body
    if mime == "text/markdown" or parseUri(url).path.toLowerAscii.endsWith(".md"):
      collectMarkdown(body, st, url, allowed)
      metadata["markdown_links_heuristic"] = %true
    collectAbsolute(body, st, url, allowed)
  of "json":
    try:
      let parsed = parseJson(body)
      st.text = body  # exact numeric lexemes, no reserialization
      var limited = false
      collectJson(parsed, st, url, allowed, 0, limited)
      metadata["link_scan_limited"] = %limited
      metadata["root_kind"] = %($parsed.kind)
      if parsed.kind == JObject:
        var keys = newJArray()
        for k, _ in parsed:
          if keys.len >= 128: break
          keys.add(%utf8Prefix(k, 256))
        metadata["top_level_keys"] = keys
        metadata["keys_truncated"] = %(parsed.len > keys.len)
    except CatchableError:
      return readerError("invalid JSON snapshot")
  of "csv":
    var p: CsvParser
    let hasHeader = input["content_type"].getStr.toLowerAscii.contains("header=present")
    if view == "answer": csvEvidence = initCsvEvidence(query)
    try:
      p.open(newStringStream(body), "snapshot")
      defer: p.close()
      var rows, columns: int
      var consistent = true
      while p.readRow():
        if rows == 0:
          columns = p.row.len
          if hasHeader:
            var header = newJArray()
            for value in p.row:
              if header.len >= 128: break
              header.add(%utf8Prefix(value, 256))
            metadata["header"] = header
            metadata["header_truncated"] = %(columns > header.len)
        elif p.row.len != columns: consistent = false
        inc rows
        if view == "answer":
          if hasHeader and rows == 1: csvEvidence.setCsvHeader(p.row)
          else: csvEvidence.addCsvRecord(p.row, rows)
        for value in p.row:
          if value.startsWith("https://") or value.startsWith("http://"):
            addReaderLink(st, value, "", url, allowed)
      st.text = body
      metadata["rows"] = %rows
      metadata["first_row_columns"] = %columns
      metadata["consistent_columns"] = %consistent
    except CatchableError:
      return readerError("invalid CSV snapshot")
  of "xml":
    # No DTD or entity declarations: do not resolve external resources.
    let lower = body.toLowerAscii
    if "<!doctype" in lower or "<!entity" in lower:
      return readerError("XML DTD/entity declarations unsupported")
    try:
      let doc = parseXml(newStringStream(body), "snapshot", errors)
      if doc.isNil or errors.len > 0: return readerError("invalid XML snapshot")
      st.text = body
      var items = 0
      let index = newJArray()
      collectXml(doc, st, url, allowed, items, index, 0)
      metadata["root_tag"] = %doc.tag
      metadata["feed_items"] = %items
      if items > 0:
        metadata["feed_index"] = index
        metadata["feed_index_truncated"] = %(items > index.len)
    except CatchableError:
      return readerError("invalid XML snapshot")
  of "html":
    let doc = parseHtml(newStringStream(prepareHtml(body, incomplete)), "snapshot", errors)
    if doc.isNil: return readerError("empty document")
    let titles = doc.findAll("title")
    if titles.len > 0: title = strutils.strip(readable(titles[0]))
    let bases = doc.findAll("base")
    if bases.len > 0:
      let candidate = resolveLink(bases[0].attrCI("href"), url, allowed)
      if candidate.len > 0: linkBase = candidate
      else: st.baseIgnored = true
    collectDeclared(doc, st, linkBase, allowed)
    let bodies = doc.findAll("body")
    if bodies.len > 0: walk(bodies[0], st, linkBase, allowed)
    else: walk(doc, st, linkBase, allowed)
  else: return readerError("unsupported content type")
  # Navigation view avoids sending full API/feed/table bodies to an LLM.
  # The caller can request full view from the same snapshot later.
  var preview = st.text
  var linkOut = st.links
  var preOut = st.preBlocks
  var tablesOut = st.tables
  if view == "navigation":
    if format in ["json", "csv", "xml"]: preview = ""
    else: preview = utf8Prefix(st.text, 8192)
    preOut = newJArray()
    tablesOut = newJArray()
    if st.links.len > 128:
      linkOut = newJArray()
      for i in 0 ..< 128: linkOut.add(st.links[i])
      st.linkLimit = true
  if view == "answer":
    let ranked = if format == "csv": finishCsvEvidence(csvEvidence)
                 else: rankEvidence(st.text, query)
    var answer = %*{"schema":"floppy.answer.v1","ok":true,"fetch_performed":false,
      "source_url":url,"http_status":httpStatus,"content_type":mime,
      "source_bytes":body.len,"source_sha256":computeSHA256(body),
      "extracted_text_sha256":computeSHA256(st.text),"title":title,
      "parser_error_count":errors.len,"preprocess_incomplete":incomplete,
      "links_truncated":st.linkLimit,"declared_paths_truncated":st.declaredLimit,
      "query_terms":ranked["query_terms"],"evidence_found":ranked["evidence_found"],
      "query_literals":ranked["query_literals"],"missing_literals":ranked["missing_literals"],
      "exact_status":ranked["exact_status"],
      "evidence":ranked["evidence"],"next_paths":rankPaths(st.links,st.declared,query),
      "resource_paths":resourcePaths(st.declared,query),
      "declared_path_count":st.declared.len,"view":"answer",
      "answer_generated":false,"offsets":"extracted text, UTF-8 bytes [start,end)"}
    if format == "csv":
      answer["offsets"] = %"parsed CSV records, one-based record_index (including declared header); text is canonical CSV, not a source-byte span"
      answer["csv_oversize_records"] = ranked["csv_oversize_records"]
    return answer
  %*{"schema": "floppy.reader.v1", "ok": true, "fetch_performed": false,
    "source_url": url, "http_status": httpStatus, "content_type": mime,
    "format": format, "original_content_type": upstream, "format_metadata": metadata,
    "link_base": linkBase, "base_ignored": st.baseIgnored, "title": title,
    "source_bytes": body.len, "source_sha256": computeSHA256(body),
    "parser_error_count": errors.len, "preprocess_incomplete": incomplete,
    "links_truncated": st.linkLimit, "omitted_input_controls": st.skippedInputs,
    "view": view, "text_truncated": preview != st.text,
    "declared_paths": st.declared, "declared_paths_truncated": st.declaredLimit,
    "pre_count": st.preBlocks.len, "table_count": st.tables.len,
    "text": preview, "links": linkOut, "pre_blocks": preOut,
    "tables": tablesOut}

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
