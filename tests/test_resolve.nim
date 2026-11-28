import std/[unittest, strutils]
import ../src/server

suite "FloppyURL Pure Nim Resolve Target URL Tests":
  test "Resolves r7 to official portal":
    check resolveTargetURL("r7") == "https://www.r7.com"
    check resolveTargetURL("R7") == "https://www.r7.com"
    check resolveTargetURL("www.r7") == "https://www.r7.com"
    check resolveTargetURL("r7.com") == "https://www.r7.com"

  test "Resolves broken https://r7 to https://www.r7.com":
    check resolveTargetURL("https://r7") == "https://www.r7.com"
    check resolveTargetURL("http://r7") == "https://www.r7.com"

  test "Resolves manafoot to https://manafoot.com.br":
    check resolveTargetURL("manafoot") == "https://manafoot.com.br"
    check resolveTargetURL("https://manafoot") == "https://manafoot.com.br"

  test "Resolves g1 and globo":
    check resolveTargetURL("g1") == "https://g1.globo.com"
    check resolveTargetURL("globo") == "https://www.globo.com"

  test "Resolves search query prefixes":
    check resolveTargetURL("pesquisa r7") == "https://html.duckduckgo.com/html/?q=r7"
    check resolveTargetURL("pesquisar noticias brasil") == "https://html.duckduckgo.com/html/?q=noticias+brasil"
    check resolveTargetURL("google python nim") == "https://html.duckduckgo.com/html/?q=python+nim"

  test "Resolves full URLs directly":
    check resolveTargetURL("https://manafoot.com.br/#!/financas") == "https://manafoot.com.br/#!/financas"
    check resolveTargetURL("https://www.google.com") == "https://www.google.com"

  test "Expands unknown single-word brand to .com":
    check resolveTargetURL("exemplo") == "https://www.exemplo.com"
