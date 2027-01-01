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

type NumericLexeme = object
  value, unit: string
  version: bool

const Units = ["tokens/s", "tok/s", "MiB/s", "GiB/s", "MB/s", "GB/s",
  "KiB/s", "KB/s", "Gb/s", "Mb/s", "GHz", "MHz", "kHz", "KiB", "MiB",
  "GiB", "TiB", "KB", "MB", "GB", "TB", "Gb", "Mb", "kb", "ms", "ns",
  "µs", "μs", "us", "min", "Hz", "s", "%"]

proc asciiWord(c: char): bool =
  c in {'A'..'Z', 'a'..'z', '0'..'9', '_'} or ord(c) >= 128

proc scanNumbers(s: string): seq[NumericLexeme] =
  ## Preserve literal spelling rather than guessing locale or converting units.
  var i = 0
  while i < s.len:
    if s[i] notin {'0'..'9'}:
      inc i
      continue
    var start = i
    let versionPrefix = i > 0 and s[i-1] in {'v','V'} and
      (i == 1 or not asciiWord(s[i-2]))
    let signPrefix = i > 0 and s[i-1] in {'+','-'} and
      (i == 1 or not asciiWord(s[i-2]))
    if signPrefix: start = i-1
    let embedded = i > 0 and asciiWord(s[i-1]) and not versionPrefix
    var separators = 0
    var dots = 0
    while i < s.len:
      if s[i] in {'0'..'9'}:
        inc i
      elif i+1 < s.len and s[i] in {'.',','} and s[i+1] in {'0'..'9'}:
        if s[i] == ',' and dots >= 1:
          # A comma after a dotted number is a cell delimiter, not a
          # decimal comma, when a version is already complete (2.4.4,12)
          # or the next cell is another dotted number (0.247,12.8).
          # Decimal comma (247,0) and thousands (1.299,90) keep working:
          # there the digits after the comma do not contain a dot, and
          # a thousands group has exactly three digits before the comma
          # with no dot after it.
          var k = i + 1
          while k < s.len and s[k] in {'0'..'9'}: inc k
          let nextCellDotted = k+1 < s.len and s[k] == '.' and
            s[k+1] in {'0'..'9'}
          if dots >= 2 or nextCellDotted:
            break
        inc separators
        if s[i] == '.': inc dots
        inc i
      else: break
    if embedded: continue
    let version = separators >= 2 and separators == dots
    # A version suffix is part of the exact literal, not a release alias.
    if version and i+1 < s.len and s[i] in {'-', '+'} and
        s[i+1] in {'A'..'Z', 'a'..'z', '0'..'9'}:
      inc i
      while i < s.len and s[i] in {'A'..'Z','a'..'z','0'..'9','-','.'}:
        if s[i] == '.' and (i+1 == s.len or not asciiWord(s[i+1])): break
        inc i
    let value = s[start ..< i]
    var unit = ""
    if not version:
      var j = i
      while j < s.len and s[j] in {' ', '\t'}: inc j
      # Case is significant: MB and Mb are distinct. Do not match a prefix.
      for candidate in Units:
        let after = j + candidate.len
        if s.continuesWith(candidate, j) and
            (after == s.len or (not asciiWord(s[after]) and s[after] != '/')):
          unit = candidate
          break
      # Ignore numbers embedded in words unless followed by a recognized unit.
      if i < s.len and asciiWord(s[i]) and unit.len == 0: continue
    result.add NumericLexeme(value:value, unit:unit, version:version)

proc literal(n: NumericLexeme): string =
  if n.unit.len == 0: n.value else: n.value & " " & n.unit

proc queryLiterals*(query: string): seq[string] =
  var seen = initHashSet[string]()
  for n in scanNumbers(query):
    let k = literal(n)
    if k notin seen:
      result.add k
      seen.incl k

proc numericSet(s: string): HashSet[string] =
  result = initHashSet[string]()
  for n in scanNumbers(s):
    result.incl n.value
    if n.unit.len > 0: result.incl literal(n)

proc includesAll(hay: HashSet[string], required: seq[string]): bool =
  for needle in required:
    if needle notin hay: return false
  true

proc conflicts(s: string, needed: seq[NumericLexeme]): bool =
  ## Avoid extending an exact-version or exact-unit record into a nearby
  ## record about a different version/value. This is a conservative
  ## locality heuristic, never a claim that a sentence asserts a fact.
  for n in scanNumbers(s):
    for q in needed:
      if q.version and n.version and n.value != q.value: return true
      if q.unit.len > 0 and n.unit == q.unit and n.value != q.value: return true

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
  let required = queryLiterals(query)
  let requiredNumbers = scanNumbers(query)
  var missing: seq[string]
  if required.len > 0:
    let allNumbers = numericSet(text)
    for x in required:
      if x notin allNumbers: missing.add x
  if missing.len > 0:
    return %*{"evidence":selected, "query_terms":q, "query_literals":required,
      "missing_literals":missing, "exact_status":"missing_literal",
      "evidence_found":false}
  if q.len == 0:
    return %*{"evidence": selected, "query_terms": q, "query_literals":required,
      "missing_literals":missing,"exact_status":"not_requested","evidence_found": false}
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
    var start = i
    var last = min(i + 2, chunks.high)
    if required.len > 0:
      let primary = text[chunks[i].a ..< chunks[i].b]
      # Exact constraints must co-occur in the primary chunk. Do not
      # satisfy a version from one row and the measurement from another.
      if not includesAll(numericSet(primary), required): continue
      var primaryCovers = true
      for term in q:
        if term notin chunks[i].terms: primaryCovers = false
      if not primaryCovers and i > 0 and chunks[i].b - chunks[i-1].a <= MaxPassageBytes and
          not conflicts(text[chunks[i-1].a ..< chunks[i-1].b], requiredNumbers):
        start = i-1
      last = i
      if not primaryCovers and i < chunks.high and chunks[i+1].b - chunks[start].a <= MaxPassageBytes and
          not conflicts(text[chunks[i+1].a ..< chunks[i+1].b], requiredNumbers):
        last = i+1
    let a = chunks[start].a
    var hit = initHashSet[string]()
    var stop = chunks[i].b
    for j in start .. last:
      if chunks[j].b - a > MaxPassageBytes: break
      stop = chunks[j].b
      for term in q:
        if term in chunks[j].terms: hit.incl(term)
    if hit.len == 0 and required.len == 0: continue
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
    if required.len > 0:
      # Prefer the record containing the required literal and query terms,
      # rather than a link label in a neighboring span.
      for term in q:
        if term in chunks[i].terms: c.score += 2.0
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
                    "coverage": c.hit.len.float / q.len.float,
                    "matched_literals":required})
    if selected.len >= limit: break
  %*{"evidence": selected, "query_terms": q, "query_literals":required,
     "missing_literals":missing,
     "exact_status": (if required.len == 0: "not_requested"
                      elif selected.len == 0: "not_coincident"
                      else: "matched_in_evidence"),
     "evidence_found": selected.len > 0}

# CSV delimiters have meaning only in the CSV parser. Rank decoded fields
# independently instead of guessing whether a comma is decimal or a delimiter.
# Keep at most four candidate rows in memory; numbers in different rows
# cannot jointly satisfy a query. A canonical row is not a raw byte span.
type
  CsvCandidate = object
    record: int
    score: float
    evidence: JsonNode
  CsvEvidenceState* = object
    terms, required: seq[string]
    present: HashSet[string]
    headerTerms: HashSet[string]
    header: seq[string]
    candidates: seq[CsvCandidate]
    oversize: int

proc initCsvEvidence*(query: string): CsvEvidenceState =
  result.terms = queryTerms(query)
  result.required = queryLiterals(query)
  result.present = initHashSet[string]()
  result.headerTerms = initHashSet[string]()

proc canonicalCsv(fields: openArray[string]): string =
  for i, field in fields:
    if i > 0: result.add ','
    if field.find({',', '"', '\r', '\n'}) >= 0:
      result.add '"'
      result.add field.replace("\"", "\"\"")
      result.add '"'
    else:
      result.add field

proc setCsvHeader*(state: var CsvEvidenceState, fields: openArray[string]) =
  for field in fields:
    for term in wordSet(field): state.headerTerms.incl term
  # Only bounded names, declared explicitly by the MIME header parameter.
  if fields.len <= 128 and canonicalCsv(fields).len <= MaxPassageBytes:
    for field in fields: state.header.add field

proc addCsvRecord*(state: var CsvEvidenceState, fields: openArray[string],
                   record: int) =
  # Gate numeric candidates before tokenizing their full rows. No need
  # to build sets of every number/word for rows that cannot match.
  if state.required.len > 0:
    var numbers = initHashSet[string]()
    for field in fields:
      for n in scanNumbers(field):
        if n.value in state.required:
          numbers.incl n.value
          state.present.incl n.value
        if n.unit.len > 0:
          let exact = literal(n)
          if exact in state.required:
            numbers.incl exact
            state.present.incl exact
    if not includesAll(numbers, state.required): return
  var terms = initHashSet[string]()
  for field in fields:
    for term in wordSet(field): terms.incl term
  var hit: seq[string]
  var dataHits = 0
  for term in state.terms:
    if term in terms:
      hit.add term
      inc dataHits
    elif term in state.headerTerms:
      hit.add term
  if hit.len == 0: return
  let row = canonicalCsv(fields)
  if row.len > MaxPassageBytes:
    inc state.oversize
    return
  var c = CsvCandidate(record: record,
    score: hit.len.float * 10.0 + dataHits.float * 2.0 -
      row.len.float / 8000.0)
  c.evidence = %*{"text":row,"record_index":record,
    "matched_terms":hit,"coverage":hit.len.float / state.terms.len.float,
    "matched_literals":state.required}
  if state.header.len > 0 and state.header.len == fields.len:
    c.evidence["column_names"] = %state.header
  state.candidates.add c
  state.candidates.sort(proc(x,y:CsvCandidate): int =
    let n = cmp(y.score,x.score)
    if n != 0: n else: cmp(x.record,y.record))
  if state.candidates.len > MaxEvidence:
    state.candidates.setLen(MaxEvidence)

proc finishCsvEvidence*(state: CsvEvidenceState): JsonNode =
  var missing: seq[string]
  for literal in state.required:
    if literal notin state.present: missing.add literal
  var evidence = newJArray()
  if missing.len == 0:
    for candidate in state.candidates:
      evidence.add candidate.evidence
  %*{"evidence":evidence,"query_terms":state.terms,
    "query_literals":state.required,"missing_literals":missing,
    "exact_status":(if missing.len > 0: "missing_literal"
                    elif state.required.len == 0: "not_requested"
                    elif evidence.len == 0: "not_coincident"
                    else: "matched_in_evidence"),
    "evidence_found":evidence.len > 0,
    "csv_oversize_records":state.oversize}

proc rankPaths*(links, declared: JsonNode, query: string): JsonNode =
  let q = queryTerms(query)
  let required = queryLiterals(query)
  let requiredNumbers = scanNumbers(query)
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
      let pathText = label & " " & u.path
      let literals = numericSet(pathText)
      let exactMatch = includesAll(literals, required)
      if required.len > 0 and not exactMatch and conflicts(pathText, requiredNumbers):
        continue
      let ws = wordSet(pathText)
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
      if required.len > 0:
        c.src["literal_match"] = %exactMatch
        if exactMatch: c.score += 20.0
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
