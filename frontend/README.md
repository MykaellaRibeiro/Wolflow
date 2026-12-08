# WolFlow Base

Crie só a base do app "WolFlow", sem telas de negócio ainda.

CONEXÃO COM O BANCO (obrigatório):

- Use o Supabase EXTERNO já selecionado: wolfos-dev (id SEU_PROJECT_REF). Não use

  Lovable Cloud e não crie projeto novo de banco.

- O app lê e escreve SOMENTE no schema "manywolf". Configure o cliente com

  db.schema = "manywolf".

- O schema "public" é de outro sistema (WolfOS). Nunca leia, crie ou altere nada nele.

PROIBIDO NO BANCO:

- Não crie tabelas, colunas, migrations, SQL, policies, triggers, funções nem Edge

  Functions. O backend já está pronto e é mantido fora do Lovable.

- Não crie tabela de perfil nem de usuário. O login usa o Supabase Auth que já existe.

O QUE CRIAR:

- Cliente Supabase em src/integrations/supabase/client.ts com db.schema = "manywolf".

- Uma página inicial simples com o título "WolFlow" e o texto "Em construção".

- Título da aba do navegador: "WolFlow".

Nada além disso. Quando terminar, me diga em qual arquivo ficou o cliente Supabase.

This project was built with [Lovable](https://lovable.dev).

## Build with Lovable

App publicado: https://wolflowv1.lovable.app/ (o editor do Lovable bloqueia as chamadas por CORS; testar sempre pelo publicado)

- **Ship faster**: describe what you want to build and Lovable handles the code.
- **Stay in sync**: every change made in Lovable is committed straight to this repository.
- **Full ownership**: this code is yours. Push to `main` on GitHub and your changes sync back into Lovable, ready for your next prompt.

## Development

Prefer working locally? You need Node.js and npm — [install with nvm](https://github.com/nvm-sh/nvm#installing-and-updating).

```sh
git clone <this-repository-url>
cd <repository-name>
npm i
npm run dev
```
