const sample = `Title: baixaki at DuckDuckGo

URL Source: https://html.duckduckgo.com/html/?q=baixaki

Markdown Content:
[](https://html.duckduckgo.com/html/?q=baixaki)

[](https://html.duckduckgo.com/html/ "DuckDuckGo")

## [Baixaki - Milhares de apps e jogos para você](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2F&rut=11904588bb008c2e288494405f1b1eda62f45f583a8440ae10bb8e40e4e5e5f9)

[![Image 1](https://external-content.duckduckgo.com/ip3/www.baixaki.com.br.ico)](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2F&rut=11904588bb008c2e288494405f1b1eda62f45f583a8440ae10bb8e40e4e5e5f9)[www.baixaki.com.br](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2F&rut=11904588bb008c2e288494405f1b1eda62f45f583a8440ae10bb8e40e4e5e5f9)

[No **baixaki** você encontra os apps e programas mais buscados e uma seleção dos principais jogos que estão em alta.](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2F&rut=11904588bb008c2e288494405f1b1eda62f45f583a8440ae10bb8e40e4e5e5f9)

## [Download de apps | Baixaki](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2Fapps%2Fcategoria&rut=f8cd418a4a4b053fc0e62dcf6fcac5d5d10038c0ca8549f89b25a44e2114fb99)

[![Image 2](https://external-content.duckduckgo.com/ip3/www.baixaki.com.br.ico)](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2Fapps%2Fcategoria&rut=f8cd418a4a4b053fc0e62dcf6fcac5d5d10038c0ca8549f89b25a44e2114fb99)[www.baixaki.com.br/apps/categoria](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2Fapps%2Fcategoria&rut=f8cd418a4a4b053fc0e62dcf6fcac5d5d10038c0ca8549f89b25a44e2114fb99)

[Encontre diversos softwares organizados por categoria aqui no **Baixaki**. Apps de comunicação, edição de vídeo e fotos, finanças, e muito mais, tudo em um só lugar](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.baixaki.com.br%2Fapps%2Fcategoria&rut=f8cd418a4a4b053fc0e62dcf6fcac5d5d10038c0ca8549f89b25a44e2114fb99)`;

function unwrap(url) {
  const m = url.match(/uddg=([^&]+)/);
  return m ? decodeURIComponent(m[1]) : url;
}

function parseSearchResults(raw) {
  const parts = raw.split(/^##\s+\[/m);
  const results = [];
  for (let i = 1; i < parts.length; i++) {
    const part = parts[i];
    const cb = part.indexOf('](');
    if (cb === -1) continue;
    const title = part.substring(0, cb).replace(/\*\*/g, '').trim();
    const after = part.substring(cb + 2);
    const cp = after.indexOf(')');
    if (cp === -1) continue;
    const cleanUrl = unwrap(after.substring(0, cp).trim());
    const rest = after.substring(cp + 1);

    let snippet = '';
    const lines = rest.split('\n');
    for (let l of lines) {
      let trimmed = l.trim();
      if (!trimmed || trimmed.startsWith('[![') || trimmed.startsWith('[](')) continue;
      // Strip domain line e.g. [www.site.com](...)
      if (/^\[[^\]]*\.(com|org|net|br|io)[^\]]*\]\(/.test(trimmed)) continue;
      // Strip markdown link brackets
      trimmed = trimmed.replace(/\[([^\]]+)\]\([^)]+\)/g, '$1');
      trimmed = trimmed.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
      if (trimmed.length > 10) {
        snippet += trimmed + ' ';
      }
    }
    let domain = cleanUrl;
    try {
      const u = new URL(cleanUrl);
      domain = u.hostname;
    } catch {}

    results.push({ title, cleanUrl, domain, snippet: snippet.trim() });
  }
  return results;
}

console.log(JSON.stringify(parseSearchResults(sample), null, 2));
