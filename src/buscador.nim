## Buscador PocketWeb portado da implementacao que ja funcionava no repo
## original em Go (kbelludoo/FloppyURL, pkg/server/server.go SearchHandler
## + Website/index.html executarBusca/abrirSiteRemoto):
##   busca -> JSON [{title, snippet, url}] -> clique -> /pack?url=
##   -> boot_url comprimida -> visualizador -> link interno repete o ciclo.
## Fonte de busca: Bing (mesma do Go), com cc/setlang pt-BR; o link de
## redirect do Bing (ck/a, parametro u=a1<base64url>) e desembrulhado aqui,
## como a UI antiga desembrulhava o do DuckDuckGo.
## Sem dependencia externa, Nim puro.

import std/[strutils, base64, json, uri]

type
  SearchItem* = object
    title*: string
    snippet*: string
    url*: string

proc decodeEntities*(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i)
      if semi > i and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        case ent
        of "amp": result.add('&'); i = semi + 1; continue
        of "lt": result.add('<'); i = semi + 1; continue
        of "gt": result.add('>'); i = semi + 1; continue
        of "quot": result.add('"'); i = semi + 1; continue
        of "apos", "#39": result.add('\''); i = semi + 1; continue
        of "nbsp": result.add(' '); i = semi + 1; continue
        else:
          var code = -1
          try:
            if ent.startsWith("#x") or ent.startsWith("#X"):
              code = parseHexInt(ent[2..^1])
            elif ent.startsWith("#"):
              code = parseInt(ent[1..^1])
          except CatchableError:
            code = -1
          if code > 0 and code < 0x110000:
            # UTF-8 manual (acentos do Bing vem como &#227; etc.)
            if code < 0x80:
              result.add(char(code))
            elif code < 0x800:
              result.add(char(0xC0 or (code shr 6)))
              result.add(char(0x80 or (code and 0x3F)))
            elif code < 0x10000:
              result.add(char(0xE0 or (code shr 12)))
              result.add(char(0x80 or ((code shr 6) and 0x3F)))
              result.add(char(0x80 or (code and 0x3F)))
            else:
              result.add(char(0xF0 or (code shr 18)))
              result.add(char(0x80 or ((code shr 12) and 0x3F)))
              result.add(char(0x80 or ((code shr 6) and 0x3F)))
              result.add(char(0x80 or (code and 0x3F)))
            i = semi + 1
            continue
    result.add(s[i])
    i += 1

proc cleanTags*(s: string): string =
  ## Equivalente ao cleanTags do Go: tira tags, decodifica, colapsa espaco.
  var raw = newStringOfCap(s.len)
  var inTag = false
  for c in s:
    if c == '<': inTag = true
    elif c == '>': inTag = false; raw.add(' ')
    elif not inTag: raw.add(c)
  result = decodeEntities(raw).splitWhitespace().join(" ")

proc unwrapSearchUrl*(url: string): string =
  ## Desembrulha redirect de buscador: Bing ck/a?u=a1<base64url> e
  ## DuckDuckGo l/?uddg=<url codificada> (comportamento da UI antiga).
  let decoded = decodeEntities(url)
  for (k, v) in decodeQuery(parseUri(decoded).query):
    if k == "uddg" and v.len > 0:
      return v
    if k == "u" and v.len > 2 and v.startsWith("a1"):
      var b64 = v[2..^1].replace('-', '+').replace('_', '/')
      while b64.len mod 4 != 0:
        b64.add('=')
      try:
        let target = decode(b64)
        if target.startsWith("http://") or target.startsWith("https://"):
          return target
      except CatchableError:
        discard
  decoded

proc hrefOf(blockHtml: string, start: int): (string, int) =
  ## (href, posicao depois do '>') do primeiro <a ... href= a partir de start.
  let lower = blockHtml.toLowerAscii()
  var i = lower.find("<a", start)
  while i >= 0:
    let gt = blockHtml.find('>', i)
    if gt < 0: return ("", -1)
    let tag = blockHtml[i .. gt]
    let hpos = tag.toLowerAscii().find("href=")
    if hpos >= 0:
      var j = hpos + 5
      if j < tag.len and tag[j] in {'"', '\''}:
        let q = tag[j]
        let e = tag.find(q, j + 1)
        if e > j:
          return (tag[j + 1 ..< e], gt + 1)
      else:
        var e = j
        while e < tag.len and tag[e] notin {' ', '>'}:
          e += 1
        return (tag[j ..< e], gt + 1)
    i = lower.find("<a", gt)
  ("", -1)

proc parseBingResults*(body: string, maxItems: int = 10): seq[SearchItem] =
  ## Porte do SearchHandler em Go: <li class="b_algo">, titulo/link do
  ## <h2><a>, resumo do primeiro <p>, no maximo 10, fora bing.com.
  let lower = body.toLowerAscii()
  var pos = 0
  while result.len < maxItems:
    let li = lower.find("b_algo", pos)
    if li < 0: break
    let nextLi = lower.find("b_algo", li + 6)
    let blockEnd = if nextLi < 0: body.len else: nextLi
    let blk = body[li ..< blockEnd]
    let blkLower = blk.toLowerAscii()
    let h2 = blkLower.find("<h2")
    if h2 >= 0:
      let (href, afterTag) = hrefOf(blk, h2)
      if href.len > 0 and afterTag > 0:
        let closeA = blkLower.find("</a>", afterTag)
        if closeA > afterTag:
          let title = cleanTags(blk[afterTag ..< closeA])
          var snippet = ""
          let pStart = blkLower.find("<p", closeA)
          if pStart >= 0:
            let pGt = blk.find('>', pStart)
            let pClose = blkLower.find("</p>", pStart)
            if pGt > pStart and pClose > pGt:
              snippet = cleanTags(blk[pGt + 1 ..< pClose])
          let target = unwrapSearchUrl(href)
          if title.len > 0 and target.startsWith("http") and
             "bing.com" notin target:
            result.add(SearchItem(title: title, snippet: snippet, url: target))
    pos = li + 6

proc searchItemsToJson*(items: seq[SearchItem]): JsonNode =
  result = newJArray()
  for it in items:
    result.add(%*{"title": it.title, "snippet": it.snippet, "url": it.url})

const PocketBuscaHtml* = """<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FloppyURL PocketWeb — buscar e navegar leve</title>
<style>
*{box-sizing:border-box}body{margin:0;font-family:system-ui,sans-serif;background:#0f1419;color:#e6edf3;line-height:1.5}
main{max-width:760px;margin:0 auto;padding:16px 14px 40px}
h1{font-size:1.35rem;margin:.3em 0}.selo{display:inline-block;background:#1c2b1a;color:#7ee787;border:1px solid #2ea043;border-radius:999px;padding:2px 10px;font-size:.8rem}
form{display:flex;gap:8px;margin:14px 0}input{flex:1;min-width:0;padding:12px;border-radius:8px;border:1px solid #2a3441;background:#161c24;color:#e6edf3;font-size:1rem}
button{padding:12px 16px;border:0;border-radius:8px;background:#2ea043;color:#fff;font-size:1rem;font-weight:700;cursor:pointer}
button.sec{background:#212b36;color:#e6edf3;border:1px solid #2a3441}
.card{background:#161c24;border:1px solid #2a3441;border-radius:12px;padding:14px;margin:12px 0}
.card a{color:#58a6ff;font-size:1.05rem;font-weight:700;text-decoration:none;overflow-wrap:anywhere}
.url{color:#7ee787;font-size:.82rem;overflow-wrap:anywhere}.snip{color:#c9d4e0;margin-top:6px}
#stats{color:#9fb0c1;font-size:.9rem;min-height:1.4em}
#viewer{display:none}iframe{width:100%;height:70vh;border:1px solid #2a3441;border-radius:8px;background:#fff}
.row{display:flex;gap:8px;align-items:center;margin:10px 0}.row .atual{flex:1;min-width:0;overflow-wrap:anywhere;color:#9fb0c1;font-size:.88rem}
footer{color:#9fb0c1;font-size:.85rem;margin-top:28px}
</style>
</head>
<body>
<main>
<span class="selo">PocketWeb · Nim 2.4.4 · busca e leitura leves</span>
<h1>Buscar e navegar com economia</h1>
<p>Digite o que procura ou o endereço de um site. A busca volta mini, você
clica e a página abre miniaturizada aqui dentro. Link dentro da página
continua navegando leve, sempre pelo Floppy.</p>
<form id="f">
<input id="q" type="search" autocomplete="off" placeholder="Ex.: notícias hoje, linguagem nim, g1.globo.com">
<button type="submit">Buscar</button>
</form>
<p id="stats" aria-live="polite"></p>
<section id="results"></section>
<section id="viewer">
<div class="row">
<button type="button" class="sec" id="voltar">← Voltar</button>
<span class="atual" id="atual"></span>
</div>
<iframe id="frame" sandbox="allow-scripts" title="Página miniaturizada"></iframe>
</section>
<footer><a href="/tube">▶ PocketTube: YouTube só por fotos + áudio</a><br>
Busca pelo Bing através do seu Floppy; página lida sem script, anúncio
nem imagem pesada. Site com login ou que só monta com JavaScript pesado pode
não abrir aqui. Quem tem o endereço deste Floppy consegue usar a busca.</footer>
</main>
<script>
var stats=document.getElementById('stats'),results=document.getElementById('results'),
viewer=document.getElementById('viewer'),frame=document.getElementById('frame'),
atual=document.getElementById('atual'),pilha=[],atualUrl='';
function fmt(n){if(n<1024)return n+' B';if(n<1048576)return (n/1024).toFixed(1)+' KB';return (n/1048576).toFixed(2)+' MB';}
function ehUrl(t){return /^https?:\/\//i.test(t)||(!/\s/.test(t)&&t.indexOf('.')>0);}
async function buscar(q){
  stats.textContent='Buscando "'+q+'" pelo Floppy...';results.innerHTML='';viewer.style.display='none';
  try{
    var r=await fetch('/search?q='+encodeURIComponent(q));
    var txt=await r.text();
    if(!r.ok)throw new Error(txt.slice(0,160));
    var items=JSON.parse(txt);
    stats.textContent=items.length+' resultados · chegaram '+fmt(new Blob([txt]).size)+' no seu aparelho';
    if(!items.length){results.innerHTML='<div class="card">Nenhum resultado. Tente outras palavras ou digite o endereço do site.</div>';return;}
    items.forEach(function(it){
      var card=document.createElement('div');card.className='card';
      var u=document.createElement('div');u.className='url';u.textContent=it.url;
      var a=document.createElement('a');a.href='#';a.textContent=it.title;
      a.onclick=function(e){e.preventDefault();abrir(it.url,true);};
      var s=document.createElement('div');s.className='snip';s.textContent=it.snippet||'';
      card.appendChild(u);card.appendChild(a);card.appendChild(s);results.appendChild(card);
    });
  }catch(e){stats.textContent='Falha na busca: '+e.message;}
}
async function desempacotar(boot){
  var dados=boot.split('#')[1].split(';').slice(5).join(';');
  var b64=dados.replace(/-/g,'+').replace(/_/g,'/');
  while(b64.length%4)b64+='=';
  var bin=atob(b64),bytes=new Uint8Array(bin.length);
  for(var i=0;i<bin.length;i++)bytes[i]=bin.charCodeAt(i);
  var ds=new DecompressionStream('deflate-raw');
  var w=ds.writable.getWriter();w.write(bytes);w.close();
  return await new Response(ds.readable).text();
}
async function abrir(url,empilha){
  if(empilha&&atualUrl)pilha.push(atualUrl);
  atualUrl=url;atual.textContent=url;
  stats.textContent='Miniaturizando '+url+' ...';
  try{
    var r=await fetch('/pack?url='+encodeURIComponent(url));
    var txt=await r.text();
    if(!r.ok)throw new Error(txt.slice(0,200));
    var d=JSON.parse(txt);
    var html=await desempacotar(d.boot_url);
    frame.srcdoc=html;viewer.style.display='block';results.innerHTML='';
    var pct=d.original_bytes>0?Math.round((1-d.compressed_bytes/d.original_bytes)*100):0;
    stats.textContent='Original '+fmt(d.original_bytes)+' → chegou '+fmt(d.compressed_bytes)+' comprimido (-'+pct+'%) · leitura de '+fmt(new Blob([html]).size);
    viewer.scrollIntoView();
  }catch(e){stats.textContent='Não abriu: '+e.message;}
}
document.getElementById('voltar').onclick=function(){
  var ant=pilha.pop();
  if(ant)abrir(ant,false);
  else{viewer.style.display='none';atualUrl='';stats.textContent='';}
};
window.addEventListener('message',function(e){
  if(e.source!==frame.contentWindow)return;
  if(e.data&&e.data.type==='POCKET_NAV'&&/^https?:\/\//i.test(e.data.url))abrir(e.data.url,true);
});
document.getElementById('f').onsubmit=function(e){
  e.preventDefault();
  var t=document.getElementById('q').value.trim();if(!t)return;
  pilha=[];atualUrl='';
  if(ehUrl(t))abrir(/^https?:\/\//i.test(t)?t:'https://'+t,false);
  else buscar(t);
};
var params=new URLSearchParams(location.search);
if(params.get('q')){document.getElementById('q').value=params.get('q');buscar(params.get('q'));}
else if(params.get('url'))abrir(params.get('url'),false);
</script>
</body>
</html>
"""
