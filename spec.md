# Especificacao Tecnica: reescrever 100% em nim o projeto FloppyURL (servidor HTTP, roteador de IA OpenAI-compatible com multi-IP egress SOCKS5, compressao RTK e empacotador PocketWeb)

> **Dominio Identificado:** HTTP API / Backend Service
> **Stack Obrigatoria:** Nim 2.2+ (ARC/ORC, zero dependencias externas)
> **Criterio de Parada:** CRITICO == 0 && MEDIO <= 1 (Aprovacao Cega Formal)

## 1. REQUISITOS INEGOCIAVEIS (P0 - Contratos Centrais)
- P0.1 [Validacao Estrita]: Todo payload JSON recebido deve ser validado contra contrato tipado, retornando HTTP 400 descritivo em caso de schema invalido.
- P0.2 [Codigos Semanticos]: Respostas HTTP com status codes precisos (200 OK, 201 Created, 400 Bad Request, 404 Not Found, 422 Unprocessable, 500 Internal).
- P0.3 [Teto de Requisicao]: Limite maximo rigido de tamanho de body (<= 1MB por padrao), rejeitando excessos com HTTP 413 Payload Too Large.
- P0.4 [Graceful Shutdown]: Tratamento deterministico de SIGINT e SIGTERM, finalizando conexoes em andamento com timeout de dreno <= 5s.

## 2. METRICAS DE QUALIDADE E RESILIENCIA (P1 - Performance & Robustez)
- P1.1 [Latencia P99]: Latencia de resposta P99 <= 50ms sob carga de teste local.
- P1.2 [Estabilidade de Memoria]: Consumo de memoria RSS estabilizado (zero vazamentos de memoria durante 10.000 requisicoes continuas).
- P1.3 [Headers de Seguranca]: Emissao compulsoria de cabecalhos de protecao (`X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`).

## 3. ERGONOMIA E RECURSOS ADICIONAIS (P2 - Otimizacoes)
- P2.1 [Healthcheck]: Endpoint `/health` e `/livez` retornando status do servico em < 2ms.
- P2.2 [Structured Logging]: Logs estruturados em formato JSON com timestamp ISO 8601 e correlacao de requests.

## 4. RESTRICOES RIGIDAS DE CONSTRUCAO
- Linguagem: Nim 2.2+ obrigatorio, compilado com `--mm:orc` ou `--mm:arc`.
- Dependencias: Zero dependencias externas alem da biblioteca padrao (`std/*`).
- Compilacao: Binario estatico, compilado com `nim c -d:release --opt:size`.
- Integridade: Fail-closed (comportamento seguro e previsivel em falha).
- Verificacao: Avaliacao compulsoria via Protocolo do Corretor Cego (bundle isolado).

## 5. ASSERCOES DE TESTE DE CAIXA-PRETA (Gabarito do Corretor Cego)
```nim
assert test_api_rejects_invalid_json_with_400()
assert test_api_rejects_payload_above_1mb_with_413()
assert test_api_latency_p99_under_50ms()
assert test_api_graceful_shutdown_drains_under_5s()
```

## 6. PROTOCOLO DE AVALIACAO CEGA
O Construtor deve gerar testes que comprovem todas as assercoes acima.
O Corretor Cego avalia exclusivamente o relatorio de execucao dos testes no bundle isolado.
