# mjml-browser 4.18.0 vendorizado (decisão 012)

- Arquivo: `mjml-browser-4.18.0.mjs`, conversão do esm.sh do pacote npm `mjml-browser@4.18.0`.
- Origem: `https://esm.sh/mjml-browser@4.18.0/denonext/mjml-browser.mjs`, baixado em 08/10/2026 (HTTP 200,
  `Cache-Control: public, max-age=31536000, immutable`).
- sha256: `34e5ebcc391a812102698ac03b28b1f8ca8a16cc6223d1e6405156740d37300d`, 1.258.068 B, só LF (o mesmo do spike
  da B5.3a). Com o autocrlf do repo o checkout pode trazer CRLF: o `mjml.test.ts` confere o sha256 depois de trocar
  CRLF por LF, como a regra de deploy da Operação.
- Sem import: `deno info` lista 1 módulo e nenhuma dependência; só `export default` (a função mjml2html).
- Licença: MIT, `LICENSE` copiado do `LICENSE.md` do pacote npm `mjml-browser@4.18.0` (integridade do pacote
  `sha512-Y3kpr3IFBk3Wm7AwONZ5vDAX7FxAaMk+RKbcKKewsuGI9oNCOSM2dWNcWVFdzZ9PF7awoaCgBSQudnJaJbUiBA==`).
- Nada é importado do esm.sh em produção: a Edge importa só este arquivo.
- Igualdade com o npm: `fixtures/mjml/*.npm.html` são a saída do `npm:mjml-browser@4.18.0` gerada por
  `scripts/gerar-fixtures-mjml.ts`; o `mjml.test.ts` compila os mesmos `.mjml` com este arquivo e compara.
- Só muda junto com a versão do grapesjs-mjml do front (hoje 1.0.8, `mjml-browser ^4.18.0`): baixar a nova
  conversão, registrar origem, data e sha256 aqui, gerar os fixtures de novo e rodar o teste.
