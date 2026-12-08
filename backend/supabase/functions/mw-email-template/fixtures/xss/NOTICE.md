# Corpus de XSS do saneador de e-mail (B5.3e)

Gerado por scripts/gerar-corpus-xss.ts; não editar à mão. Só texto: nenhum arquivo daqui é importado pela Edge.

| Arquivo | Fonte | Commit | Licença | sha256 do arquivo de origem | Vetores |
|---|---|---|---|---|---|
| dompurify.json | github.com/cure53/DOMPurify, test/fixtures/expect.mjs (tag 3.4.16), só o campo payload | b9b9d80f7e401771c2ccaef5f45def7eec8f27d7 | Apache-2.0 (a DOMPurify é dual Apache-2.0 ou MPL-2.0; usamos a Apache), LICENSES/Apache-2.0.txt | 1c8f8dad1874fcd375665070a8e2be8e011b63a6d6b2ce27ab08585e324eef75 | 221 (atributos 69, condicional 1, css 63, html 75, mutacao 13) |
| blns.json | github.com/minimaxir/big-list-of-naughty-strings, blns.txt, seções Script Injection, XXE Injection (XML), Special Characters, Right-To-Left Strings, Trick Unicode, Zalgo Text, Terminal escape codes | db33ec7b1d5d9616a88c76394b7d0897bd0b97eb | MIT, LICENSES/MIT-blns.txt | e87d3889599277616e183d4cf806bdf5b8cc408636c9bbba2b0701a211d98f7e | 266 (atributos 177, condicional 2, css 27, html 29, mutacao 2, unicode 29) |
| email.json | escritos para o WolFlow (CSS, marcas do Outlook, VML, atributos de e-mail, mutação) | nosso | do repositório | não se aplica | 66 (atributos 15, condicional 18, css 29, mutacao 4) |

Total: 553 vetores. Repetidos dentro da mesma fonte saem.

sha256 dos arquivos gerados:

| Arquivo | sha256 |
|---|---|
| dompurify.json | 62bafc7af36ebffc5443924703ef22121dbfc90d008ef7bcc48f4e61b6e2b01d |
| blns.json | ddc285cb3738a622d75ad54ca6a765680034d7d41b8e7e9f2258732264dfe786 |
| email.json | cb361d58fabb921a60eaf642a27107b87376dc28674b4762e69f12dba11a3a62 |

Fora do corpus: OWASP XSS Filter Evasion Cheat Sheet (CC BY-SA 4.0) e HTML5 Security Cheatsheet da cure53 (MPL-2.0),
por decisão da dona em 10/10 (só licença permissiva por agora; opção futura em docs/pendencias-tecnicas.md, seção
B5.3e); PortSwigger XSS cheat sheet, sem licença ("we are not providing a license").
