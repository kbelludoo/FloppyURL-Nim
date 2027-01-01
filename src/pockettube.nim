## PocketTube dentro do Floppy: visitar o YouTube so por fotos e ouvir
## so o audio, gastando quase nada de internet (ideia do usuario,
## viabilidade medida em 2026-12-31: foto 9-17 KB, audio economico
## ~375 KB/min, sessao ~4 MB contra 29-71 MB do video normal).
##
## Quem extrai e o yt-dlp (ferramenta externa, Unlicense; versao
## declarada no relatorio de instalacao), porque o YouTube exige
## assinatura/token que o Nim puro ainda nao gera. A cara, as rotas,
## o cache e o fluxo de audio sao Nim puro. Uso pessoal pelo link do
## tunel dele, nunca servico publico. Sem login, sem conta, sem
## contornar idade/paywall/DRM: video restrito devolve erro honesto.
## Nada de biblioteca baixada: so cache em memoria de busca/info e da
## URL do fluxo (expira sozinha); o audio passa direto, sem gravar.
##
## Cookies da conta dele (decisao do usuario em 2026-12-31, ele paga
## Premium): se existir o arquivo privado de cookies, so a extracao
## do audio o usa (--cookies). Busca e fotos seguem sem conta, para
## a sessao ser usada o minimo possivel. Sem arquivo, comportamento
## igual ao de antes (erro honesto + player oficial de reserva).
## O conteudo do arquivo nunca vai para log, tela ou relatorio.

import std/[asyncdispatch, httpclient, json, os, strutils, tables, times,
            uri]
when defined(posix):
  import std/posix

const
  TubeSearchMax* = 20
  TubeTimeoutMs* = 45_000      # yt-dlp busca/info (medido 8-12 s)
  TubeSearchCacheSec = 600
  TubeVideoCacheSec = 1800
  TubeMaxCacheEntries = 64
  TubeMaxAudioConcurrent* = 3

type
  TubeItem* = object
    id*: string
    title*: string
    channel*: string
    duration*: int
  TubeVideo* = object
    id*: string
    title*: string
    channel*: string
    duration*: int
    description*: string
    abr*: float
    ext*: string
    streamUrl*: string
    streamExpires*: int64
  CacheEntry[T] = object
    at: int64
    value: T

var searchCache {.threadvar.}: Table[string, CacheEntry[seq[TubeItem]]]
var videoCache {.threadvar.}: Table[string, CacheEntry[TubeVideo]]
var tmpCounter {.threadvar.}: int

proc ytDlpPath*(): string =
  ## Caminho do yt-dlp: env ou ao lado do binario do Floppy.
  let env = getEnv("FLOPPY_YTDLP", "")
  if env.len > 0: return env
  let beside = getAppDir() / "yt-dlp"
  if fileExists(beside): return beside
  "yt-dlp"

proc cookiesPath*(): string =
  ## Caminho fixo e privado dos cookies: env ou ~/.config/floppyurl/
  ## (fora do repo, fora da pasta servida). Nunca o conteudo, so o caminho.
  let env = getEnv("FLOPPY_YT_COOKIES", "")
  if env.len > 0: return env
  getHomeDir() / ".config" / "floppyurl" / "youtube-cookies.txt"

proc cookieArgs*(): seq[string] =
  ## --cookies <arquivo> somente se o arquivo existir e nao estiver
  ## vazio. Aperta a permissao para 600 toda vez, por seguranca.
  let path = cookiesPath()
  try:
    if fileExists(path) and getFileSize(path) > 0:
      setFilePermissions(path, {fpUserRead, fpUserWrite})
      return @["--cookies", path]
  except CatchableError:
    discard
  @[]

proc validVideoId*(id: string): bool =
  if id.len != 11: return false
  for c in id:
    if c notin {'A'..'Z', 'a'..'z', '0'..'9', '-', '_'}: return false
  true

proc runYtDlp(args: seq[string],
              timeoutMs: int): Future[(bool, string)] {.async.} =
  ## Roda o yt-dlp sem shell (fork/exec, saida em arquivo temporario
  ## porque o JSON de info passa de 600 KB e travaria num pipe),
  ## com timeout e kill. Devolve (ok, saida-ou-motivo).
  when not defined(posix):
    return (false, "PocketTube so roda no servidor Linux do Floppy")
  else:
    tmpCounter += 1
    let tmp = getTempDir() / ("pockettube-" & $getCurrentProcessId() &
                              "-" & $tmpCounter & ".out")
    let fd = posix.open(tmp.cstring, O_WRONLY or O_CREAT or O_TRUNC, 0o600)
    if fd < 0:
      return (false, "sem arquivo temporario")
    let pid = posix.fork()
    if pid == 0:
      # Filho: stdout+stderr no arquivo, exec direto, sem shell.
      discard posix.dup2(fd, 1)
      discard posix.dup2(fd, 2)
      discard posix.close(fd)
      var argv: seq[cstring] = @[ytDlpPath().cstring]
      for a in args: argv.add(a.cstring)
      argv.add(nil)
      discard posix.execvp(ytDlpPath().cstring, cast[cstringArray](addr argv[0]))
      posix.exitnow(127)
    discard posix.close(fd)
    if pid < 0:
      removeFile(tmp)
      return (false, "nao consegui iniciar o extrator")
    var waited = 0
    var status: cint = 0
    while true:
      let r = posix.waitpid(pid, status, WNOHANG)
      if r == pid: break
      if waited >= timeoutMs:
        discard posix.kill(pid, SIGKILL)
        discard posix.waitpid(pid, status, 0)
        removeFile(tmp)
        return (false, "o extrator demorou demais")
      await sleepAsync(100)
      waited += 100
    var output = ""
    try:
      output = readFile(tmp)
    except CatchableError:
      discard
    removeFile(tmp)
    let exitedOk = WIFEXITED(status) and WEXITSTATUS(status) == 0
    if not exitedOk:
      # Ultima linha do erro, sem despejar o log inteiro na tela.
      var last = ""
      for line in output.splitLines():
        if line.strip().len > 0: last = line.strip()
      if "Sign in to confirm you" in output and "not a bot" in output:
        if cookieArgs().len > 0:
          return (false, "o YouTube barrou mesmo com a sessao salva " &
            "(cookie vencido ou conta pedindo verificacao); a busca " &
            "e as fotos funcionam, o audio economico nao saiu")
        return (false, "o YouTube barrou a extracao pelo IP da VPS " &
          "(pediu login anti-robo); a busca e as fotos funcionam, " &
          "o audio economico nao saiu desta vez")
      if "Sign in to confirm" in output or "age" in output.toLowerAscii() and
         "confirm" in output.toLowerAscii():
        return (false, "video com restricao de idade/login nao entra no PocketTube")
      if "Private video" in output:
        return (false, "video privado")
      if "requested format is not available" in output.toLowerAscii():
        return (false, "o YouTube nao entregou a faixa de audio " &
          "nesta tentativa (trava de formato/token)")
      if "not available" in output.toLowerAscii():
        return (false, "video nao disponivel aqui")
      return (false, "o extrator falhou: " & last[0 ..< min(last.len, 160)])
    (true, output)

proc parseFlatItems*(output: string, maxItems: int): seq[TubeItem] =
  ## Linhas JSON do --flat-playlist -> itens mini (id/titulo/canal/duracao).
  for line in output.splitLines():
    if result.len >= maxItems: break
    let t = line.strip()
    if t.len == 0 or t[0] != '{': continue
    try:
      let v = parseJson(t)
      let id = v{"id"}.getStr()
      if not validVideoId(id): continue
      result.add(TubeItem(
        id: id,
        title: v{"title"}.getStr(),
        channel: if v{"channel"}.getStr().len > 0: v{"channel"}.getStr()
                 else: v{"uploader"}.getStr(),
        duration: v{"duration"}.getInt()))
    except CatchableError:
      continue

proc itemsToJson*(items: seq[TubeItem]): JsonNode =
  result = newJArray()
  for it in items:
    result.add(%*{"id": it.id, "title": it.title, "channel": it.channel,
                  "duration": it.duration})

proc pruneCache[T](cache: var Table[string, CacheEntry[T]], ttl: int64) =
  let nowSec = getTime().toUnix()
  var dead: seq[string] = @[]
  for k, e in cache:
    if nowSec - e.at > ttl: dead.add(k)
  for k in dead: cache.del(k)
  while cache.len > TubeMaxCacheEntries:
    for k in cache.keys:
      cache.del(k)
      break

proc tubeSearch*(q: string): Future[(bool, seq[TubeItem], string)] {.async.} =
  let key = q.strip().toLowerAscii()
  pruneCache(searchCache, TubeSearchCacheSec)
  if searchCache.hasKey(key):
    return (true, searchCache[key].value, "")
  let (ok, output) = await runYtDlp(@[
    "--no-warnings", "--flat-playlist", "--dump-json",
    "--socket-timeout", "15", "--retries", "1",
    "ytsearch" & $TubeSearchMax & ":" & q.strip()], TubeTimeoutMs)
  if not ok:
    return (false, @[], output)
  let items = parseFlatItems(output, TubeSearchMax)
  if items.len == 0:
    return (false, @[], "nenhum video encontrado")
  searchCache[key] = CacheEntry[seq[TubeItem]](
    at: getTime().toUnix(), value: items)
  (true, items, "")

proc streamExpiry(url: string): int64 =
  ## O link do fluxo traz expire=<unix>; sem ele, vale 50 min no cache.
  for (k, v) in decodeQuery(parseUri(url).query):
    if k == "expire":
      try: return parseInt(v) - 120
      except CatchableError: discard
  getTime().toUnix() + 3000

proc potArgs*(): seq[string] =
  ## Provedor de token PO (bgutil HTTP local, servico floppy-pot):
  ## sem ele o YouTube so entrega storyboard mesmo com cookies.
  ## Script sob demanda estourou o timeout na Oracle (14,5 s so para
  ## abrir), por isso o servidor local aquecido, so em 127.0.0.1.
  @["--extractor-args",
    "youtubepot-bgutilhttp:base_url=http://127.0.0.1:4416"]

proc tubeVideo*(id, quality: string, owner = false,
                forceRefresh = false): Future[(bool, TubeVideo, string)] {.async.} =
  ## Info + URL da faixa so de audio. Qualidade economica por padrao
  ## (~50 kbps medidos); "alta" sobe ate ~160 kbps. Cookies da conta
  ## SO no modo dono (owner=true); visitante nunca toca neles.
  let key = id & "|" & quality & "|" & (if owner: "dono" else: "visita")
  pruneCache(videoCache, TubeVideoCacheSec)
  if not forceRefresh and videoCache.hasKey(key):
    let v = videoCache[key].value
    if v.streamExpires > getTime().toUnix():
      return (true, v, "")
  let fmt = if quality == "alta": "ba[abr<=160]/ba"
            else: "ba[abr<=64]/ba[abr<=96]/ba"
  var args = @["--no-warnings", "--no-playlist", "--dump-json",
    "--socket-timeout", "15", "--retries", "1"]
  if owner:
    args.add(cookieArgs())
    args.add(potArgs())
  args.add(["-f", fmt, "https://www.youtube.com/watch?v=" & id])
  let (ok, output) = await runYtDlp(args, TubeTimeoutMs)
  if not ok:
    return (false, TubeVideo(), output)
  var v: JsonNode
  try:
    v = parseJson(output)
  except CatchableError:
    return (false, TubeVideo(), "resposta do extrator nao entendi")
  let streamUrl = v{"url"}.getStr()
  let host = parseUri(streamUrl).hostname.toLowerAscii()
  if not streamUrl.startsWith("https://") or
     not (host.endsWith(".googlevideo.com") or host == "googlevideo.com"):
    return (false, TubeVideo(), "fluxo de audio fora do esperado")
  var desc = v{"description"}.getStr()
  if desc.len > 1500: desc = desc[0 ..< 1500] & "…"
  let video = TubeVideo(
    id: id,
    title: v{"title"}.getStr(),
    channel: if v{"channel"}.getStr().len > 0: v{"channel"}.getStr()
             else: v{"uploader"}.getStr(),
    duration: v{"duration"}.getInt(),
    description: desc,
    abr: v{"abr"}.getFloat(),
    ext: v{"ext"}.getStr("webm"),
    streamUrl: streamUrl,
    streamExpires: streamExpiry(streamUrl))
  videoCache[key] = CacheEntry[TubeVideo](at: getTime().toUnix(), value: video)
  (true, video, "")

proc tubeNext*(title, channel,
               excludeId: string): Future[(bool, seq[TubeItem], string)] {.async.} =
  ## Proximos videos: busca pelo titulo+canal, fora o atual. Chamado
  ## pela pagina depois que o audio ja comecou, para nao atrasar a abertura.
  var words: seq[string] = @[]
  for w in title.splitWhitespace():
    if words.len >= 6: break
    words.add(w)
  let q = (words.join(" ") & " " & channel).strip()
  let (ok, items, why) = await tubeSearch(q)
  if not ok:
    return (false, @[], why)
  var next: seq[TubeItem] = @[]
  for it in items:
    if it.id != excludeId and next.len < 10:
      next.add(it)
  (true, next, "")

proc validRangeHeader*(r: string): bool =
  ## So "bytes=<ini>-[<fim>]" simples passa para o fluxo.
  if not r.startsWith("bytes="): return false
  let spec = r[6..^1]
  let dash = spec.find('-')
  if dash < 0: return false
  let a = spec[0 ..< dash]
  let b = spec[dash + 1 .. ^1]
  if a.len == 0 and b.len == 0: return false
  for c in a:
    if c notin {'0'..'9'}: return false
  for c in b:
    if c notin {'0'..'9'}: return false
  true

const PocketTubeHtml* = """<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>PocketTube — fotos + áudio, sem baixar o vídeo</title>
<style>
*{box-sizing:border-box}body{margin:0;font-family:system-ui,sans-serif;background:#0f1419;color:#e6edf3;line-height:1.5}
main{max-width:900px;margin:auto;padding:16px 14px 40px}
h1{font-size:1.35rem;margin:.3em 0}.selo{display:inline-block;background:#1c2b1a;color:#7ee787;border:1px solid #2ea043;border-radius:999px;padding:2px 10px;font-size:.8rem}
form{display:flex;gap:8px;margin:14px 0}input{flex:1;min-width:0;padding:12px;border-radius:8px;border:1px solid #2a3441;background:#161c24;color:#e6edf3;font-size:1rem}
button{padding:12px 16px;border:0;border-radius:8px;background:#2ea043;color:#fff;font-size:1rem;font-weight:700;cursor:pointer}
button.sec{background:#212b36;color:#e6edf3;border:1px solid #2a3441}
#stats{color:#9fb0c1;font-size:.9rem;min-height:1.4em}
.grade{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:12px}
.cartao{color:inherit;text-decoration:none;background:#161c24;border-radius:10px;overflow:hidden;cursor:pointer;border:0;text-align:left;padding:0;font:inherit}
.cartao img{width:100%;display:block;aspect-ratio:16/9;object-fit:cover;background:#212b36}
.t{display:block;padding:8px 8px 0;font-size:.9rem;font-weight:600}
.d{display:block;padding:2px 8px 8px;color:#8b98a5;font-size:.8rem}
#player{display:none}.foto{width:100%;border-radius:12px;aspect-ratio:16/9;object-fit:cover;background:#212b36}
audio{width:100%;margin:12px 0}.desc{color:#c9d4e0;white-space:pre-wrap;overflow-wrap:anywhere}
.row{display:flex;gap:8px;align-items:center;margin:10px 0;flex-wrap:wrap}
footer{color:#9fb0c1;font-size:.85rem;margin-top:28px}a{color:#58a6ff}
</style>
</head>
<body>
<main>
<span class="selo">PocketTube · Nim 2.4.4 · só fotos + áudio</span>
<h1>YouTube sem baixar o vídeo</h1>
<p>Busque, navegue só pelas fotos e clique para ouvir só o áudio.
Uma foto pesa uns 12 KB e o áudio econômico uns 375 KB por minuto:
dez minutos ouvindo gastam menos que abrir a página normal do YouTube.</p>
<div class="row"><span id="modo">Modo visitante: busca e fotos livres, áudio pelo player oficial.</span>
<button type="button" class="sec" id="btn-entrar">Entrar (dono)</button>
<button type="button" class="sec" id="btn-sair" style="display:none">Sair</button></div>
<form id="f">
<input id="q" type="search" autocomplete="off" placeholder="Ex.: linguagem nim, notícias, nome da música">
<button type="submit">Buscar</button>
</form>
<p id="stats" aria-live="polite"></p>
<section id="grade" class="grade"></section>
<section id="player">
<div class="row"><button type="button" class="sec" id="voltar">← Voltar</button>
<label>Qualidade <select id="qual"><option value="eco">econômica</option>
<option value="alta">maior</option></select></label></div>
<img class="foto" id="foto" alt="">
<h2 id="titulo"></h2>
<p id="canal"></p>
<audio id="audio" controls preload="metadata"></audio>
<div id="reserva" style="display:none">
<p id="reserva-msg"></p>
<button type="button" class="sec" id="btn-reserva">Ouvir pelo player oficial (gasta o vídeo junto)</button>
<div id="embed"></div>
</div>
<p class="desc" id="desc"></p>
<h3>Próximos vídeos</h3>
<section id="proximos" class="grade"></section>
</section>
<footer><a href="/">← Voltar para a busca web do Floppy</a><br>
Vídeo com idade, login ou bloqueio não abre aqui. Visitante usa sem a
conta do dono; o áudio econômico é só do dono, com senha.</footer>
</main>
<script>
var stats=document.getElementById('stats'),grade=document.getElementById('grade'),
player=document.getElementById('player'),audio=document.getElementById('audio'),
atual=null,dono=false;
async function verModo(){
  try{
    var r=await fetch('/tube/modo');var d=await r.json();dono=!!d.dono;
  }catch(e){dono=false;}
  document.getElementById('modo').textContent=dono?
    'Modo dono: áudio econômico ligado.':
    'Modo visitante: busca e fotos livres, áudio pelo player oficial. O áudio econômico é só do dono.';
  document.getElementById('btn-entrar').style.display=dono?'none':'';
  document.getElementById('btn-sair').style.display=dono?'':'none';
}
document.getElementById('btn-entrar').onclick=async function(){
  var s=prompt('Senha do dono:');if(!s)return;
  var r=await fetch('/tube/login',{method:'POST',
    headers:{'Content-Type':'application/json'},
    body:JSON.stringify({senha:s})});
  if(r.ok){await verModo();stats.textContent='Entrou no modo dono.';}
  else{var d=await r.json().catch(function(){return{};});
    stats.textContent='Não entrou: '+(d.error||r.status);}
};
document.getElementById('btn-sair').onclick=async function(){
  await fetch('/tube/logout',{method:'POST'});await verModo();
  stats.textContent='Saiu do modo dono.';
};
verModo();
function fmt(n){if(n<1024)return n+' B';if(n<1048576)return (n/1024).toFixed(1)+' KB';return (n/1048576).toFixed(2)+' MB';}
function dur(s){if(!s)return '';var h=Math.floor(s/3600),m=Math.floor(s%3600/60),r=s%60;
function p(x){return (x<10?'0':'')+x;}return h?h+':'+p(m)+':'+p(r):m+':'+p(r);}
function cartao(it){
  var b=document.createElement('button');b.className='cartao';b.type='button';
  var img=document.createElement('img');img.loading='lazy';img.alt='';
  img.src='https://i.ytimg.com/vi/'+it.id+'/mqdefault.jpg';
  var t=document.createElement('span');t.className='t';t.textContent=it.title;
  var d=document.createElement('span');d.className='d';
  d.textContent=(it.channel||'')+(it.duration?' · '+dur(it.duration):'');
  b.appendChild(img);b.appendChild(t);b.appendChild(d);
  b.onclick=function(){abrir(it);};
  return b;
}
async function buscar(q){
  stats.textContent='Buscando "'+q+'" ...';grade.innerHTML='';
  player.style.display='none';audio.pause();
  try{
    var r=await fetch('/tube/search?q='+encodeURIComponent(q));
    var txt=await r.text();
    if(!r.ok)throw new Error(JSON.parse(txt).error||txt.slice(0,160));
    var d=JSON.parse(txt);
    stats.textContent=d.items.length+' vídeos · a lista chegou com '+fmt(new Blob([txt]).size)+
      ' + fotos de uns 12 KB cada';
    d.items.forEach(function(it){grade.appendChild(cartao(it));});
    if(!d.items.length)stats.textContent='Nenhum vídeo encontrado.';
  }catch(e){stats.textContent='Falha na busca: '+e.message;}
}
async function abrir(it){
  var id=(typeof it==='string')?it:it.id;
  if(!dono){
    atual=(typeof it==='string')?{id:id,title:'',channel:''}:it;
    document.getElementById('foto').src='https://i.ytimg.com/vi/'+id+'/hqdefault.jpg';
    document.getElementById('titulo').textContent=atual.title||'';
    document.getElementById('canal').textContent=atual.channel||'';
    document.getElementById('desc').textContent='';
    audio.removeAttribute('src');
    grade.innerHTML='';player.style.display='block';
    document.getElementById('reserva').style.display='block';
    document.getElementById('reserva-msg').textContent=
      'Modo visitante: ouça pelo player oficial (baixa o vídeo junto). '+
      'O áudio econômico, só o som, é do dono com senha.';
    document.getElementById('embed').innerHTML='';
    stats.textContent='Modo visitante, sem a conta do dono.';
    proximos(atual);player.scrollIntoView();return;
  }
  stats.textContent='Preparando o áudio ...';
  try{
    var qual=document.getElementById('qual').value;
    var r=await fetch('/tube/video?id='+id+'&q='+qual);
    var txt=await r.text();
    if(!r.ok)throw new Error(JSON.parse(txt).error||txt.slice(0,160));
    var v=JSON.parse(txt);atual=v;
    document.getElementById('foto').src='https://i.ytimg.com/vi/'+id+'/hqdefault.jpg';
    document.getElementById('titulo').textContent=v.title;
    document.getElementById('canal').textContent=(v.channel||'')+
      (v.duration?' · '+dur(v.duration):'')+
      (v.abr?' · áudio ~'+Math.round(v.abr)+' kbps ('+fmt(v.abr*1000/8*60)+'/min)':'');
    document.getElementById('desc').textContent=v.description||'';
    audio.src='/tube/audio?id='+id+'&q='+qual;
    grade.innerHTML='';player.style.display='block';
    stats.textContent='Tocando só o áudio. O vídeo não desceu.';
    audio.play().catch(function(){stats.textContent='Toque no play para ouvir.';});
    player.scrollIntoView();
    document.getElementById('reserva').style.display='none';
    proximos(v);
  }catch(e){
    stats.textContent='Áudio econômico não saiu: '+e.message;
    atual={id:id,title:'',channel:''};
    document.getElementById('foto').src='https://i.ytimg.com/vi/'+id+'/hqdefault.jpg';
    document.getElementById('titulo').textContent='';
    document.getElementById('canal').textContent='';
    document.getElementById('desc').textContent='';
    grade.innerHTML='';player.style.display='block';
    document.getElementById('reserva').style.display='block';
    document.getElementById('reserva-msg').textContent=
      'Reserva honesta: o player oficial toca, mas baixa o vídeo junto '+
      '(sem a economia do áudio sozinho).';
    document.getElementById('embed').innerHTML='';
    player.scrollIntoView();
  }
}
document.getElementById('btn-reserva').onclick=function(){
  if(!atual)return;
  var f=document.createElement('iframe');
  f.src='https://www.youtube-nocookie.com/embed/'+atual.id+'?autoplay=1';
  f.width='100%';f.height='220';f.frameBorder='0';
  f.allow='autoplay; encrypted-media';f.allowFullscreen=true;
  var box=document.getElementById('embed');box.innerHTML='';box.appendChild(f);
};
async function proximos(v){
  var box=document.getElementById('proximos');box.innerHTML='';
  try{
    var r=await fetch('/tube/next?id='+v.id+'&t='+encodeURIComponent(v.title)+
      '&c='+encodeURIComponent(v.channel||''));
    if(!r.ok)return;
    var d=await r.json();
    d.items.forEach(function(it){box.appendChild(cartao(it));});
  }catch(e){}
}
document.getElementById('voltar').onclick=function(){
  audio.pause();player.style.display='none';
  var q=document.getElementById('q').value.trim();
  if(q)buscar(q);
};
document.getElementById('qual').onchange=function(){if(atual)abrir(atual.id);};
document.getElementById('f').onsubmit=function(e){
  e.preventDefault();
  var t=document.getElementById('q').value.trim();if(t)buscar(t);
};
var params=new URLSearchParams(location.search);
if(params.get('q')){document.getElementById('q').value=params.get('q');buscar(params.get('q'));}
</script>
</body>
</html>
"""
