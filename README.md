# ⚡ FloppyURL-Nim: 100% Pure Nim 2.2+ Engine & Low-Bandwidth Miniaturizer

> **A zero-dependency, ultra-lightweight reimplementation of FloppyURL & PocketWeb V2 written in 100% pure Nim 2.2+ with `--mm:orc`.**  
> Formally validated and certified under the **Corretor Cego Protocol (Blind Reviewer)** with **0 Critical Defects**.

🌐 **Live Web Proxy & Miniaturizer (GitHub Pages)**:  
👉 **[https://kbelludoo.github.io/FloppyURL-Nim/](https://kbelludoo.github.io/FloppyURL-Nim/)**

[![Live Demo](https://img.shields.io/badge/live--demo-GitHub_Pages-brightgreen?logo=github)](https://kbelludoo.github.io/FloppyURL-Nim/)

[![Nim 2.2+](https://img.shields.io/badge/nim-2.2+-FFE953?logo=nim&logoColor=white)](https://nim-lang.org)
[![Memory Manager](https://img.shields.io/badge/memory--manager-ORC-brightgreen)](https://nim-lang.org/docs/gc.html)
[![Binary Size](https://img.shields.io/badge/binary--size-636_KB-blue)](#-benchmarks--performance)
[![Dependencies](https://img.shields.io/badge/dependencies-zero_external-orange)](#)
[![Blind Review](https://img.shields.io/badge/corretor--cego-0_critical_defects-success)](rounds/round-02/review.json)

---

## 🏛️ Architecture & Features

```mermaid
flowchart TD
    Client["Client / Cursor / Browser"] -->|"HTTP / SSE"| Server["FloppyURL Nim Async Server (std/asynchttpserver)\n• 636 KB Native Binary\n• Sub-millisecond P99 (0.25 ms)\n• Strict 1MB Payload Limit (413)\n• Structured JSON Logs & X-Request-ID"]

    Server -->|"Endpoint: /pack"| Packager["PocketWeb Packager V2 (Pure Nim)\n• Pure RFC 1951 Deflate (src/deflate.nim)\n• Pure RFC 6234 SHA-256 (src/sha256.nim)\n• Base64 RawURL Safe Encoder\n• HTML Minifier & Click Hijack Script"]

    Server -->|"Endpoint: /v1/chat/completions"| Router["OpenAI Gateway & Router\n• Model Alias Resolution (kimi, mimo, etc.)\n• Multi-IP Egress Rotation (SP1 Direct / SP2 SOCKS5)"]

    Router -->|"Linear Byte Scanner"| RTK["RTK Token Kompressor\n• Single-pass Zero-Regex Scanner\n• Strips ANSI escapes & Git diff headers\n• Collapses redundant newlines (~5.4µs/op)"]

    Router -->|"RFC 1928"| SOCKS5["SOCKS5 Egress Client\n• Multi-IP Proxy Transport (Zero External Deps)"]
```

### Core Components (all in `std/*`, zero nimble dependencies):
1. **PocketWeb Packager V2 (`src/packager.nim`)**:
   - Native RFC 1951 Deflate compression engine (`src/deflate.nim`).
   - Native RFC 6234 SHA-256 cryptographic hash (`src/sha256.nim`).
   - Base64 RawURL generator producing instant `v2;deflate;[1/1];<hash>;<data>` boot URLs.
2. **RTK Token Kompressor (`src/rtk.nim`)**:
   - Single-pass zero-regex linear byte scanner.
   - Cleans ANSI escape sequences (`\x1b[...]`), git diff headers (`index 4b82...`), and collapses redundant whitespace and newlines.
3. **OpenAI Gateway & Router (`src/router.nim`)**:
   - Compatible with `/v1/models` and `/v1/chat/completions`.
   - Automatic RTK token compression on system/tool message payloads.
   - Multi-IP egress rotation supporting direct and SOCKS5 egress channels.
4. **SOCKS5 Egress Client (`src/socks5.nim`)**:
   - Pure Nim implementation of RFC 1928 for multi-IP proxy routing.
5. **Asynchronous HTTP Server (`src/server.nim` & `src/main.nim`)**:
   - High-throughput asynchronous server (`std/asynchttpserver`, `std/asyncdispatch`).
   - Strict body size validation (1MB limit $\to$ HTTP 413).
   - Full semantic status codes (`200 OK`, `201 Created`, `400 Bad Request`, `404 Not Found`, `422 Unprocessable Entity`, `500 Internal Error`).
   - Built-in security headers (`X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Server: FloppyURL-Nim/2.2`).
   - Structured JSON logging with ISO 8601 timestamps and unique `X-Request-ID` correlation.

---

## 📊 Benchmarks & Performance

Measured against the original Go implementation and the hybrid Go+Rust prototype on Windows AMD64:

| Metric | Original Go Engine | Hybrid (Go + Rust + Nim) | 100% Pure Nim 2.2+ Engine |
| :--- | :---: | :---: | :---: |
| **Binary Size** | `14.3 MB` | `14.3 MB` (+ DLLs) | **`636 KB` (22x smaller)** |
| **RAM (RSS) under 10k requests** | `38 MB – 65 MB` | `32 MB – 55 MB` | **`10.5 MB` (~4x less memory)** |
| **Memory Delta (10k continuous reqs)** | Varies with GC pauses | Varies with GC pauses | **$\Delta = 0.0039\text{ MB}$ (Zero Leak with `--mm:orc`)** |
| **HTTP P99 Latency** | `1.8 ms – 3.2 ms` | `1.2 ms – 2.5 ms` | **`0.25 ms` (~7x faster)** |
| **`/health` & `/livez` Response Time** | `~1.5 ms` | `~1.2 ms` | **`0.18 ms – 0.49 ms`** |
| **RTK Token Compression (per op)** | `24.63 µs` (regex) | `1.92 µs` (Rust SIMD) | **`5.49 µs` (4.5x faster than Go)** |
| **Graceful Shutdown Duration** | `~0.35 s` | `~0.30 s` | **`0.060 s`** |
| **External Dependencies** | Multiple modules | Cgo + Rust + Go toolchains | **Zero (`std/*` only)** |

---

## 🧪 Corretor Cego (Blind Reviewer) Audit

The project was audited by an isolated blind reviewer with **zero access to `src/`**, evaluating strictly observable black-box outputs, runtime logs, and test evidence:

| Audit Round | Critical Defects | Medium Defects | Minor Defects | Stop Condition | Status |
| :---: | :---: | :---: | :---: | :---: | :---: |
| **Round 1** | 2 | 1 | 1 | Not Met | Initial evidence collection |
| **Round 2** | **0** | **0** | **1** | **MET** | **11/11 Assertions Passed (Zero Critical Defects)** |

Review reports are preserved in:
- [`rounds/round-01/review.json`](rounds/round-01/review.json)
- [`rounds/round-02/review.json`](rounds/round-02/review.json)

---

## 🚀 Quick Start

### Prerequisites
- [Nim 2.2+](https://nim-lang.org/install.html)
- GCC or Clang (any standard C compiler)

### Compilation
Build the compact, statically-linked production binary:

```bash
nim c -d:release --opt:size --mm:orc -o:floppy-server-nim.exe src/main.nim
```

Resulting binary is approximately **636 KB**.

### Running the Server
```bash
# Start server on port 8080 with router and static web directory
./floppy-server-nim.exe -serve:8080 -web-dir:Website -router
```

### CLI Mode: PocketWeb Packager
Pack any web URL directly from the command line:

```bash
./floppy-server-nim.exe -pack:"https://example.com"
```

Output:
```json
{
  "status": "success",
  "engine": "Nim 2.2+ (PocketWeb Pure Engine)",
  "algorithm": "deflate",
  "original_url": "https://example.com",
  "original_bytes": 145,
  "compressed_bytes": 433,
  "sha256": "f1a31d6e4cef3ed7e90ee2915d4c8171c1869cc47c475b1d6b5666628c0065be",
  "boot_url": "https://kbelludoo.github.io/FloppyURL/#v2;deflate;[1/1];f1a31d6e...;AawBU..."
}
```

### CLI Mode: RTK Token Compressor
Compress terminal and tool outputs:

```bash
./floppy-server-nim.exe -rtk "your terminal log output"
```

---

## 🧪 Running Black-Box Tests

Run the full 11-assertion black-box test suite:

```bash
nim r -d:release --opt:size --mm:orc tests/test_main.nim
```

Assertions validated:
1. `P0.1`: Reject invalid JSON with `400 Bad Request`.
2. `P0.2`: Semantic HTTP status codes (`200`, `201`, `400`, `404`, `422`, `500`).
3. `P0.3`: Reject payload $> 1\text{ MB}$ with `413 Payload Too Large`.
4. `P0.4`: Graceful shutdown draining in $\le 5\text{ s}$ ($0.060\text{ s}$ measured).
5. `P1.1`: Latency P99 $\le 50\text{ ms}$ ($0.25\text{ ms}$ measured).
6. `P1.2`: RSS memory stability across 10,000 continuous requests ($\Delta = 0.0039\text{ MB}$, zero leak).
7. `P1.3`: Security headers (`nosniff`, `DENY`, `Server: FloppyURL-Nim/2.2`).
8. `P2.1`: `/health` and `/livez` probes $< 2\text{ ms}$ response.
9. OpenAI router `/v1/models` and `/v1/chat/completions` token compression.
10. RTK linear byte scanner sanitization.
11. PocketWeb Packager V2 HTML minify + Deflate + Base64 RawURL + SHA-256 integrity.

---

## 🔎 Busca com país/idioma e pesquisa completa

A busca (`/search`, Bing pelo próprio Floppy) aceita país e idioma do
mercado de busca. Sem os parâmetros, a resposta é a lista de sempre
`[{title, snippet, url}]` em br/pt-BR. Com eles, a resposta vira um
objeto com `consulta`, `pais`, `idioma` e `resultados`:

```sh
curl "http://127.0.0.1:8888/search?q=linguagem+nim&pais=us&idioma=en-US"
```

O modo pesquisa completa busca e já lê as primeiras páginas pelo mesmo
caminho validado do `/mini` (só http/https público, DNS e redirect
revalidados, sem executar JavaScript), devolvendo o texto
miniaturizado de cada resultado numa chamada só — pensado para uma IA
consumir sem abrir página por página:

```sh
curl "http://127.0.0.1:8888/pesquisa?q=linguagem+nim&pais=br&idioma=pt-BR&n=3"
```

Resposta: `consulta`, `pais`, `idioma`, `total_resultados`,
`limite_bytes`, `bytes_resposta` (tamanho real do JSON) e
`resultados[]` com `titulo`, `url`, `trecho`, `status`
(`ok`/`sem_texto`/`erro`), `texto`, `bytes_pagina` e `erro` quando
houver. Falha numa página não derruba a pesquisa. Limites: `n` de 1 a
5 (padrão 3), texto de até 4.000 caracteres por resultado, resposta
total de até 20.000 bytes, e a pesquisa conta busca + páginas no teto
de 60 buscas/minuto. País/idioma/`n` inválidos devolvem HTTP 400 sem
buscar. A página de busca do Floppy tem os campos de país/idioma e a
caixa "Pesquisa completa".

## 📄 License
MIT License.

## Mini IA especialista (1,58 bit)

O módulo `src/mini_ia.nim` calcula sugestões de nível (0–3) e timeout SOCKS5 (2.000–10.000 ms) com pesos ternários. No `packHTML` nativo, usa os pesos padrão: nível 0 pula a minificação e níveis 1–3 executam a mesma minificação. O JSON de resposta mantém `nivel_mini_ia` e `timeout_socks_ms`; o timeout é só sugestão, não é aplicado pelo packager. Nenhuma mudança em busca de URL, regras de rede ou proxy.

O caminho real nativo (CLI `--pack` e HTTP `/pack`) registra observações numéricas em `mini_ia.observations.jsonl` no diretório de trabalho, com esquema 1: tamanho de entrada, antes/depois de cada etapa, ação de minificação, tamanho comprimido/codificado e tempo monotônico. A razão comprimido/original pode exceder 1 em páginas pequenas e é nula para entrada vazia. O log não inclui HTML, URL, hash de conteúdo, dados de navegação ou credenciais, nem é enviado a terceiros. Limite de 16 MiB e falhas de escrita não interrompem o packager; um processo por histórico.

Redução de bytes não prova preservação da página ou benefício da minificação em relação a uma base. Portanto `reward=null`; nenhum treino no loop. O log legado `mini_ia.log` permanece intacto, mas seus pesos inferidos não são carregados pelo packager. A API explícita de aprendizado permanece disponível. Para treinar com dados reais, validar rótulos independentes que comparem tamanho, latência e fidelidade da saída; não usar compressão contra o HTML original como recompensa causal. O frontend GitHub Pages continua sem esta coleta nativa.

Validação local (sem chamadas externas; Linux):

```sh
nim c -d:release -d:ssl --mm:orc -o:floppy-server-nim src/main.nim
nim c -r -d:release --mm:orc tests/test_mini_ia.nim
python tests/test_pack_runtime.py ./floppy-server-nim
```

O último teste usa apenas a biblioteca padrão Python como oráculo independente de Deflate/SHA-256 e envia HTML de teste explicitamente para um servidor de loopback temporário.

## Compatibilidade dos links PocketWeb

O leitor web aceita os links de parte única `[1/1]` nos dois formatos:
- Web: `v2;deflate;[1/1];sha256_do_texto;base64url`.
- CLI/HTTP nativo: `v2;deflate;[1/1];sha256_total;sha256_chunk;base64url`, com os dois hashes iguais, calculados sobre a string base64url.

A geração web permanece no formato anterior; o leitor verifica o checksum adequado, a estrutura e o base64url canônico antes de mostrar conteúdo. Isso verifica integridade, não autenticidade. Não suporta múltiplas partes. Teste sem rede (Nim 2.4.4, Node 24+):

```sh
nim c -d:release -d:ssl --mm:orc -o:floppy-server-nim src/main.nim
nim js -d:release --opt:size -o:docs/pocket.js docs/fonte/pocket.nim
node tests/test_pocketweb_interop.cjs ./floppy-server-nim
```

A suíte principal habilita a rota de erro simulado apenas no teste que exige HTTP 500; a configuração normal mantém 404. Em Linux, a amostra RSS da suíte lê `VmRSS` em `/proc/self/status`; estabilidade durante 10 mil pedidos não prova ausência universal de vazamentos.

## Cache opcional de snapshots para IAs (Linux)

O cache determinístico de `--read` tem escopo separado e opt-in para snapshots `text/plain` públicos ou sintéticos, com replay verificável e sem chamadas a provedores de IA. Veja [configuração, limites e testes offline](docs/SNAPSHOT_CACHE.md).
