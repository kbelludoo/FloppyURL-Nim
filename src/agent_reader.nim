## Deterministic lexical retrieval over text already extracted by Floppy.
## No model calls, Javascript, network or invented factual answers.
import std/[json, unicode, strutils, sets, tables, algorithm, math, uri]

const
  MaxPassageBytes = 900
  MaxEvidence = 4
  MaxQueryBytes* = 256
  MaxTerms = 24
  StopWords = ["a", "o", "as", "os", "de", "da", "do", "das", "dos", "e",
    "em", "um", "uma", "para", "por", "com", "que", "qual", "quais",
    "quanto", "quantos", "como", "quando", "onde", "se", "na", "no", "nos",
    "nas", "ao", "é", "the", "of", "a", "an", "to", "in", "is", "are",
    "was", "were", "and", "or", "for", "with", "what", "which", "how",
    "many", "much", "does", "do", "can", "on", "from", "by", "it", "this",
    "that", "at", "be", "as", "its"]

type Span = object
  a, b: int # half-open byte offsets in extracted text
  terms: HashSet[string]

proc fold(r: Rune): Rune =
  let lo = unicode.toLower(r)
  case $lo
  of "á", "à", "â", "ã", "ä": Rune(ord('a'))
  of "é", "è", "ê", "ë": Rune(ord('e'))
  of "í", "ì", "î", "ï": Rune(ord('i'))
  of "ó", "ò", "ô", "õ", "ö": Rune(ord('o'))
  of "ú", "ù", "û", "ü": Rune(ord('u'))
  of "ç": Rune(ord('c'))
  else: lo

proc wordSet(s: string, query = false): HashSet[string] =
  result = initHashSet[string]()
  var current = ""
  template flush() =
    if current.len > 0:
      if not query or ((current.len >= 2 or current[0] in {'0'..'9'}) and
                       current notin StopWords):
        result.incl(current)
      current = ""
  for r in s.runes:
    if unicode.isAlpha(r) or int(r) in ord('0') .. ord('9'):
      current.add $fold(r)
    else:
      flush()
  flush()

proc queryTerms*(query: string): seq[string] =
  if query.len == 0 or query.len > MaxQueryBytes or validateUtf8(query) != -1:
    return
  for word in wordSet(query, true): result.add word
  result.sort()
  if result.len > MaxTerms: result.setLen(0)

proc byteBoundary(s: string, p: int): int =
  result = min(p, s.len)
  while result > 0 and result < s.len and (ord(s[result]) and 0xC0) == 0x80:
    dec result

proc splitSpans(s: string): seq[Span] =
  var i = 0
  while i < s.len:
    while i < s.len and s[i] in {' ', '\r', '\n', '\t'}: inc i
    if i >= s.len: break
    var stop = s.find('\n', i)
    if stop < 0: stop = s.len
    if stop - i > 512:
      stop = byteBoundary(s, i + 512)
      var split = stop
      while split > i + 250 and s[split-1] notin {' ', '\t', ',', ';'}: dec split
      if split > i + 250: stop = split
    result.add(Span(a:i,b:stop,terms:wordSet(s[i ..< stop])))
    i = stop

proc rankEvidence*(text: string, query: string): JsonNode =
  let q = queryTerms(query)
  let selected = newJArray()
  if q.len == 0:
    return %*{"evidence": selected, "query_terms": q, "evidence_found": false}
  let chunks = splitSpans(text)
  var dfs = initTable[string,int]()
  for chunk in chunks:
    for term in q:
      if term in chunk.terms: dfs[term] = dfs.getOrDefault(term) + 1
  type Candidate = object
    a,b: int
    hit: seq[string]
    score: float
  var candidates: seq[Candidate]
  for i in 0..<chunks.len:
    # Score two to three nearby spans so a multiline explanation stays intact.
    let a = chunks[i].a
    var hit = initHashSet[string]()
    var stop = chunks[i].b
    for j in i ..< min(i + 3, chunks.len):
      if chunks[j].b - a > MaxPassageBytes: break
      stop = chunks[j].b
      for term in q:
        if term in chunks[j].terms: hit.incl(term)
    if hit.len == 0: continue
    var c = Candidate(a:a,b:stop)
    for term in q:
      if term in hit:
        c.hit.add term
        c.score += 1.0 + ln((chunks.len.float + 1.0) /
                            (dfs.getOrDefault(term).float + 1.0))
    # Favor coverage over repeat count; source order breaks ties.
    let excerpt = text[a ..< stop]
    let unique = wordSet(excerpt)
    # Short navigation labels often repeat a question but provide no fact.
    # Modest support for surrounding terms and sentence punctuation favors
    # explanatory passages without outweighing matched-term coverage.
    c.score += hit.len.float * 10.0
    c.score += min(max(unique.len - hit.len, 0), 16).float * 0.11
    if excerpt.find({'.', ':', ';', '!'}) >= 0: c.score += 0.45
    c.score -= (stop-a).float / 8000.0
    candidates.add c
  candidates.sort(proc(x,y: Candidate): int =
    let n = cmp(y.score,x.score)
    if n != 0: n else: cmp(x.a,y.a))
  var taken: seq[Candidate]
  let limit = if text.len <= 4096: 2 else: MaxEvidence
  var seenText = initHashSet[string]()
  for c in candidates:
    var overlap = false
    for x in taken:
      if c.a < x.b and x.a < c.b: overlap = true
    let excerpt = text[c.a ..< c.b]
    let canonical = strutils.splitWhitespace(excerpt).join(" ")
    if overlap or canonical in seenText: continue
    seenText.incl(canonical)
    taken.add c
    selected.add(%*{"text": text[c.a ..< c.b], "start_byte": c.a,
                    "end_byte": c.b, "matched_terms": c.hit,
                    "coverage": c.hit.len.float / q.len.float})
    if selected.len >= limit: break
  %*{"evidence": selected, "query_terms": q,
     "evidence_found": selected.len > 0}

proc rankPaths*(links, declared: JsonNode, query: string): JsonNode =
  let q = queryTerms(query)
  type Candidate = object
    src: JsonNode
    hits: HashSet[string]
    labelHits: HashSet[string]
    score: float
    order: int
  var candidates: seq[Candidate]
  var seen = initHashSet[string]()
  var dfs = initTable[string,int]()
  for group in [links, declared]:
    for entry in group:
      let kind = entry{"kind"}.getStr("link")
      if kind notin ["link", "document_relation"]: continue
      let url = entry{"url"}.getStr
      if url.len == 0 or url in seen: continue
      seen.incl(url)
      let label = entry{"label"}.getStr
      let u = parseUri(url)
      let ws = wordSet(label & " " & u.path)
      let ls = wordSet(label)
      var c = Candidate(src: %*{"url":url,"path":u.path,
          "label":label,"kind":kind,"rel":entry{"rel"}.getStr},
          order:candidates.len, hits:initHashSet[string](),
          labelHits:initHashSet[string]())
      for term in q:
        if term in ws:
          c.hits.incl(term)
          dfs[term] = dfs.getOrDefault(term) + 1
        if term in ls: c.labelHits.incl(term)
      candidates.add c
  for c in candidates.mitems:
    for term in q:
      if term in c.hits:
        let rarity = ln((candidates.len.float + 1) /
                        (dfs.getOrDefault(term).float + 1))
        # Project names repeated in every path provide no navigational signal.
        if rarity > 0.2 or term in c.labelHits:
          c.score += rarity + (if term in c.labelHits: 2.0 else: 0.5)
    if c.src["kind"].getStr == "document_relation": c.score += 0.25
  candidates.sort(proc(x,y:Candidate):int =
    let n = cmp(y.score,x.score)
    if n != 0: n else: cmp(x.order,y.order))
  result = newJArray()
  for c in candidates:
    if c.score <= 0: continue
    result.add(c.src)
    if result.len == 4: break

proc resourcePaths*(declared: JsonNode, query: string): JsonNode =
  ## Explicitly declared resources only. Never inspect or execute their
  ## contents, and never suggest a form submission.
  let q = queryTerms(query)
  result = newJArray()
  for e in declared:
    if e{"kind"}.getStr notin ["script_resource", "resource", "frame_resource", "media_resource"]:
      continue
    let alias = if e{"kind"}.getStr == "script_resource": " javascript" else: ""
    let words = wordSet(e{"path"}.getStr & " " & e{"kind"}.getStr &
                        " " & e{"label"}.getStr & alias)
    var matched = false
    for term in q:
      if term in words: matched = true
    if matched: result.add e
    if result.len == 6: break
