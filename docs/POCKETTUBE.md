# PocketTube — modo visitante e modo dono

O PocketTube roda dentro do FloppyURL (`/tube`): busca vídeos, navega
só pelas fotos e toca só o áudio, gastando pouca internet. Ele tem dois
modos, e a regra central é simples: **visitante nunca usa a conta do
dono**.

## Visitante (sem senha)

- Busca, navega pelas fotos e vê os próximos vídeos.
- Ouve pelo player oficial embutido (baixa o vídeo junto, sem a
  economia do áudio puro).
- `/tube/video` e `/tube/audio` respondem **401** sem sessão de dono.
- A extração de visitante nunca recebe os cookies da conta do dono.

## Dono (com senha)

- Entra pela senha na própria página (`/tube/login`); a sessão dura
  12 horas, em cookie `HttpOnly` restrito a `/tube`.
- Só o dono ouve o áudio econômico (só o som), extraído com os cookies
  da conta dele quando o arquivo privado de cookies existe no servidor.
- 5 senhas erradas travam o login por 15 minutos.
- Nenhuma rota devolve cookie, e-mail, nome da conta, histórico,
  inscrições ou qualquer ação na conta.

## Primeiro acesso (criar a senha do dono)

1. No servidor, gerar o token de uso único (vale 24 horas; no disco
   fica só o hash dele):

   ```sh
   ./floppy-server-nim -tube-setup-token
   ```

2. Abrir `/tube/primeiro-acesso?token=<token>` e digitar a senha
   escolhida. Ela é guardada só como hash com salt (SHA-256 iterado
   100 mil vezes), em arquivo privado `600` fora do repositório
   (`~/.config/floppyurl/`, ou `FLOPPY_AUTH_DIR` se definido).
3. O token queima no uso: o mesmo link não define senha de novo.

Os cookies da conta, quando usados, ficam em arquivo privado fora do
repositório (`~/.config/floppyurl/youtube-cookies.txt`, ou
`FLOPPY_YT_COOKIES`), permissão `600`, e o conteúdo nunca vai para log,
tela ou relatório. Sem esse arquivo, o modo dono se comporta como
antes: erro honesto e player oficial de reserva.

## Limites honestos

- Vídeo com restrição de idade, privado ou com bloqueio de login não
  abre aqui; a resposta é o erro, sem contorno.
- O YouTube pode barrar a extração pelo IP do servidor mesmo com
  cookies (cookie vencido ou pedido de verificação); busca e fotos
  seguem funcionando e o visitante não é afetado.
- A senha do dono protege o áudio econômico e o uso da conta; ela não
  é uma tranca geral do Floppy — quem tem o endereço do servidor usa
  busca, miniaturização e o modo visitante.

## Testes

```sh
nim r -d:release -d:ssl --mm:orc tests/test_tubeauth.nim
nim r -d:release -d:ssl --mm:orc tests/test_pockettube.nim
nim r -d:release -d:ssl --mm:orc tests/test_security.nim
```
