import { assertEquals } from "jsr:@std/assert@1";
import { dmarcStatus, organizationalDomain, type ResolveTxt } from "./dmarc.ts";

// DNS falso: registros por nome; "nx" = não existe (NotFound); "erro" = falha de DNS; nome ausente = "nx"
function dns(table: Record<string, string[][] | "nx" | "erro">) {
  const asked: string[] = [];
  const resolve: ResolveTxt = (name) => {
    asked.push(name);
    const v = table[name] ?? "nx";
    if (v === "nx") return Promise.reject(new Deno.errors.NotFound(`no record ${name}`));
    if (v === "erro") return Promise.reject(new Error(`timeout ${name}`));
    return Promise.resolve(v);
  };
  return { resolve, asked };
}

const OK = [["v=DMARC1; p=reject; rua=mailto:d@cliente.com.br"]];

Deno.test("ok: um TXT v=DMARC1 no próprio domínio, sem consultar o organizacional", async () => {
  const d = dns({ "_dmarc.cliente.com.br": OK });
  assertEquals(await dmarcStatus("cliente.com.br", d.resolve), "ok");
  assertEquals(d.asked, ["_dmarc.cliente.com.br"]);
});

Deno.test("ok: registro em pedaços (TXT > 255) e com espaço no v = DMARC1", async () => {
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [["v=DMAR", "C1; p=none"]] }).resolve), "ok");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [["v = DMARC1;p=none"]] }).resolve), "ok");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [["v=DMARC1"]] }).resolve), "ok");
});

Deno.test("missing: não existe; só TXT de outro tipo; dois DMARC (RFC 7489 manda ignorar); prefixo parecido", async () => {
  assertEquals(await dmarcStatus("a.com", dns({}).resolve), "missing");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [["v=spf1 -all"]] }).resolve), "missing");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [...OK, ...OK] }).resolve), "missing");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [["v=DMARC10; p=none"]] }).resolve), "missing");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [["x v=DMARC1; p=none"]] }).resolve), "missing");
  assertEquals(await dmarcStatus("a.com", dns({ "_dmarc.a.com": [] }).resolve), "missing");
});

Deno.test("unknown: erro de DNS no próprio domínio, sem cair no organizacional", async () => {
  const d = dns({ "_dmarc.news.cliente.com.br": "erro", "_dmarc.cliente.com.br": OK });
  assertEquals(await dmarcStatus("news.cliente.com.br", d.resolve), "unknown");
  assertEquals(d.asked, ["_dmarc.news.cliente.com.br"]);
});

Deno.test("organizacional: subdomínio sem DMARC usa o do domínio organizacional (ok, missing ou unknown)", async () => {
  const ok = dns({ "_dmarc.cliente.com.br": OK });
  assertEquals(await dmarcStatus("news.cliente.com.br", ok.resolve), "ok");
  assertEquals(ok.asked, ["_dmarc.news.cliente.com.br", "_dmarc.cliente.com.br"]);
  assertEquals(await dmarcStatus("news.cliente.com.br", dns({}).resolve), "missing");
  assertEquals(await dmarcStatus("news.cliente.com.br", dns({ "_dmarc.cliente.com.br": "erro" }).resolve), "unknown");
  // o domínio já é o organizacional: uma consulta só
  const one = dns({});
  assertEquals(await dmarcStatus("cliente.com.br", one.resolve), "missing");
  assertEquals(one.asked, ["_dmarc.cliente.com.br"]);
});

Deno.test("organizationalDomain: sufixos públicos (com.br, co.uk), sem os privados; inválido dá null", () => {
  assertEquals(organizationalDomain("news.cliente.com.br"), "cliente.com.br");
  assertEquals(organizationalDomain("a.b.empresa.co.uk"), "empresa.co.uk");
  assertEquals(organizationalDomain("mail.empresa.com"), "empresa.com");
  // github.io é sufixo privado: fica de fora, o organizacional é github.io
  assertEquals(organizationalDomain("cliente.github.io"), "github.io");
  assertEquals(organizationalDomain("com.br"), null);
  assertEquals(organizationalDomain(""), null);
});

Deno.test("nunca lança: resolvedor que lança algo que não é Error dá unknown", async () => {
  const resolve: ResolveTxt = () => Promise.reject("texto solto");
  assertEquals(await dmarcStatus("a.com", resolve), "unknown");
});
