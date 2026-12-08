# Evolution da Wolf com o "marcar todos" nativo

O que é: a Evolution API 2.3.7 oficial com uma alteração pequena nossa. Ela ganha a opção `mentionsAll`, que em grupo
manda o @all verde do WhatsApp (o mesmo do app), em texto e em imagem com legenda. Nada mais muda: quem não usa a
opção nova (Nexo, WolfOS) continua igual.

Desde 21/10 há uma 2ª alteração (0002): o áudio da mensagem de voz é baixado inteiro antes da conversão. Sem ela, um
m4a gravado no Windows (e alguns de celular) chegava como voz de 0:00 que não toca; agora converte, e se o arquivo não
servir a Evolution responde erro (o disparo mostra "o arquivo não pode ser enviado"), em vez de mandar uma voz vazia.

Arquivos desta pasta:
- `0001-mw-mentions-all.patch`: a alteração do "marcar todos", sobre a tag 2.3.7 (commit
  `cd800f2976e1e5b682fbf86a01ee4d85ae61f370`).
- `0002-mw-audio-tempfile.patch`: a alteração do áudio, sobre a tag 2.3.7 já com o 0001.
- `Dockerfile`: o Dockerfile oficial da tag 2.3.7 com os 2 patches dentro, nessa ordem. É ele que vai para o Easypanel.

## Publicar o 0002 (áudio)

1. Aba **Source** (já em Dockerfile): apague o conteúdo e cole o `Dockerfile` desta pasta inteiro, sem mudar nada.
2. **Save** e **Deploy**. Não precisa trocar nenhuma variável.
3. Conferir: o Evolution Manager abre, as instâncias seguem connected e os logs não têm erro de inicialização. Depois, a
   prova da B1 com o áudio (o mesmo teste.m4a do Gravador de Som) tem de chegar tocando no celular de outro membro.
4. Se um áudio não servir, o log mostra `processAudio: ffmpeg falhou` (sem dado pessoal) e o disparo fica com a parte
   em falha.
5. Voltar só o 0002: cole o Dockerfile da versão anterior (só o 0001: o deste arquivo no commit `dfae5cc` do WolFlow),
   **Save** e **Deploy**. Voltar tudo: veja "Voltar atrás" abaixo.

Prazo combinado: versão alterada provada até 11h do dia seguinte ao deploy; se não, volta à oficial até 12h (os
clientes reais conectam às 14h).

## Antes

1. No Easypanel, abra o projeto "automacao", serviço "evolution-api", aba **Source**. Anote o que está lá:
   `Docker Image` = `evoapicloud/evolution-api:v2.3.7`. É para esse valor que se volta, se precisar.
2. Aba **Mounts** (ou **Volumes**): no volume `instances` (`/evolution/instances`), crie um **Volume Backup** e espere
   terminar.
3. Confirme no Evolution Manager que a instância do 81 está **connected** e anote o horário.

## Trocar para a versão alterada

1. Aba **Source**: troque de "Docker Image" para **Dockerfile**.
2. Abra o arquivo `Dockerfile` desta pasta, copie o conteúdo inteiro e cole no campo do Easypanel. Não mude nada nele.
3. Aba **Environment**: troque o valor de `AUTHENTICATION_API_KEY` por uma chave nova, longa e aleatória (por exemplo,
   64 caracteres gerados por um gerador de senhas). Guarde a chave nova no cofre de senhas da Wolf. Nunca cole a chave
   em chat, e-mail ou documento.
4. **Save** e depois **Deploy**. O Easypanel monta a imagem no servidor: baixa o código do GitHub, aplica o patch e
   compila. Leva alguns minutos (o servidor precisa de acesso ao GitHub e ao npm).
5. Se o deploy falhar na linha do `sha256sum` ou do `git apply`, o Dockerfile colado veio diferente do arquivo: cole de
   novo, inteiro.

## Conferir

1. O Evolution Manager abre e pede a chave nova (a antiga não entra mais).
2. A instância do 81 continua **connected**, sem pedir QR.
3. Aba **Logs** do serviço: sem erro de banco, de Redis ou de inicialização.
4. Atualize a chave nos sistemas que usam a Evolution (ordem abaixo). Depois disso, a prova do "marcar todos" no
   grupo "MW teste 1" é a próxima etapa da B1.

## Trocar a chave nos sistemas

A chave mestra (`AUTHENTICATION_API_KEY`) é usada pelo WolFlow, pelo Nexo e pelo WolfOS. Até cada um receber a chave
nova, as chamadas dele à Evolution são recusadas (as instâncias conectadas e os tokens de instância não mudam).

WolFlow: o secret `MW_EVOLUTION_API_KEY` do Supabase (projeto de construção). Ele é lido pelas Edges
`mw-wa-connect`, `mw-wa-worker` e `mw-job-worker`.
1. Logo depois do Deploy acima, no painel do Supabase: Edge Functions → Secrets → `MW_EVOLUTION_API_KEY` → colar a
   chave nova → salvar.
2. Conferir: no Evolution Manager, o 81 segue connected; no WolFlow, a próxima volta do cron do `mw-wa-worker`
   (1 min) roda sem erro de autorização (401) nos logs da Edge.
3. Nexo e WolfOS: cada um troca a chave no lugar dele, na mesma janela.

## Voltar atrás

1. Aba **Source**: troque para **Docker Image** e coloque `evoapicloud/evolution-api:v2.3.7`.
2. **Save** e **Deploy**.
3. A chave nova pode continuar (não precisa voltar a antiga, que foi exposta).
4. Confira de novo: Evolution Manager abre e o 81 segue connected. Se a instância tiver sumido, restaure o
   **Volume Backup** do volume `instances`.

## O que difere do Dockerfile oficial da tag 2.3.7

- No lugar dos `COPY` do código (o Easypanel não tem o repositório), um `git clone` da tag 2.3.7 do GitHub, conferido
  pelo commit.
- Dois passos novos que aplicam os patches 0001 e 0002, nessa ordem; cada um vai dentro do Dockerfile em base64 e é
  conferido pelo sha256 antes.
- `cp ./.env.example ./.env` no lugar de `COPY ./.env.example ./.env`.
- O resto é igual: mesma base `node:24-alpine`, mesmos pacotes, `npm ci`, geração do Prisma, `npm run build`, mesmo
  estágio final, porta 8080 e mesmo comando de início.
