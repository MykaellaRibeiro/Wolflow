import { assertEquals } from "jsr:@std/assert@1";
import { parse } from "jsr:@std/csv@1";
import {
  classify,
  convertField,
  decode,
  detectEncoding,
  errorsCsv,
  isReservedEmail,
  type FieldType,
  MAX_ROWS,
  normalizeEmail,
  normalizePhone,
  parseMapping,
  readSheet,
  safeCell,
  type Sheet,
} from "./csv.ts";

const enc = (s: string) => new TextEncoder().encode(s);
// windows-1252 só com os caracteres usados aqui (ç, ã, é, Â, ©)
function cp1252(s: string): Uint8Array {
  const map: Record<string, number> = { "ç": 0xe7, "ã": 0xe3, "é": 0xe9, "Â": 0xc2, "©": 0xa9 };
  return new Uint8Array([...s].map((c) => map[c] ?? c.charCodeAt(0)));
}
async function sheetOf(text: string): Promise<Sheet> {
  const sheet = await readSheet(text);
  if (typeof sheet !== "object" || sheet === null) throw new Error(`arquivo não lido: ${sheet}`);
  return sheet;
}

Deno.test("detectEncoding: UTF-8 puro (com e sem BOM) é UTF-8, sem escolha", () => {
  const bom = new Uint8Array([0xef, 0xbb, 0xbf, ...enc("Conceição")]);
  assertEquals(detectEncoding(bom), "utf-8");
  assertEquals(decode(bom, "utf-8"), "Conceição");
  assertEquals(detectEncoding(enc("email;nome\na@x.com;Ana\n")), "utf-8");
});

Deno.test("detectEncoding: windows-1252 puro é ambíguo; lido como windows-1252 quando escolhido", () => {
  const bytes = cp1252("Conceição;José, nº 1");
  assertEquals(detectEncoding(bytes), "ambiguous");
  assertEquals(decode(bytes, "windows-1252"), "Conceição;José, nº 1");
});

Deno.test("detectEncoding: caso do Codex, Â© é em windows-1252 (C2 A9 é © em UTF-8) é ambíguo, não recusado", () => {
  const bytes = cp1252("Â© é");
  assertEquals([...bytes], [0xc2, 0xa9, 0x20, 0xe9]);
  assertEquals(detectEncoding(bytes), "ambiguous");
  assertEquals(decode(bytes, "windows-1252"), "Â© é");
  assertEquals(decode(bytes, "utf-8"), "© �");
  // UTF-8 com um byte windows-1252 no mesmo arquivo também vai para a escolha
  const mixed = new Uint8Array([...enc("email;nome\nana@x.com;Conceição\nbia@x.com;Jos"), 0xe9, 0x0a]);
  assertEquals(detectEncoding(mixed), "ambiguous");
});

Deno.test("detectEncoding: byte que o windows-1252 não tem e que não é UTF-8 é null", () => {
  assertEquals(detectEncoding(new Uint8Array([...cp1252("Jos"), 0x81])), null);
});

Deno.test("readSheet: separador do cabeçalho, aspas com separador e quebra, linha em branco fora", async () => {
  const semi = await readSheet('E-mail;Nome\r\na@x.com;"Silva; Ana"\r\n;;\r\n\r\nb@x.com;"Linha\nDois"\r\n');
  assertEquals(semi, {
    separator: ";",
    headers: ["E-mail", "Nome"],
    rows: [["a@x.com", "Silva; Ana"], ["b@x.com", "Linha\nDois"]],
  });
  assertEquals((await sheetOf("email,nome\na@x.com,Ana\n")).separator, ",");
  assertEquals((await sheetOf("email\tnome\na@x.com\tAna\n")).rows, [["a@x.com", "Ana"]]);
  assertEquals(await readSheet("email\n"), { separator: ",", headers: ["email"], rows: [] });
  assertEquals(await readSheet("\n \n"), null);
  assertEquals(await readSheet(""), null);
});

Deno.test("readSheet: 50 mil linhas passam; 60 mil e 5 milhões de linhas param na 50.001ª", async () => {
  assertEquals((await sheetOf("e\n" + "a\n".repeat(MAX_ROWS))).rows.length, MAX_ROWS);
  assertEquals(await readSheet("e\n" + "a\n".repeat(60_000)), "too_many_rows");
  // 10 MB de linhas mínimas: não guarda registros além da 50.001ª
  assertEquals(await readSheet("e\n" + "a\n".repeat(5_000_000)), "too_many_rows");
});

Deno.test("normalizeEmail: minúsculas, pontas e invisíveis fora; inválidos null", () => {
  assertEquals(normalizeEmail("  Joao.Silva@Example.COM "), "joao.silva@example.com");
  assertEquals(normalizeEmail("​ana+lista@gmail.com﻿"), "ana+lista@gmail.com");
  assertEquals(normalizeEmail("o'neil@sub.example.com.br"), "o'neil@sub.example.com.br");
  for (
    const bad of [
      "",
      "a@b",
      "a@@b.com",
      "a b@c.com",
      ".a@b.com",
      "a.@b.com",
      "a..b@c.com",
      "joão@x.com",
      "a@-x.com",
      "a@x.123",
      "nao-e-email",
      `${"a".repeat(65)}@x.com`,
      `a@${"b".repeat(250)}.com`,
    ]
  ) {
    assertEquals(normalizeEmail(bad), null, bad);
  }
});

Deno.test("normalizePhone: celular BR sem o 9 ganha o 9 (local de 6 a 9)", () => {
  assertEquals(normalizePhone("(81) 8765-4321"), "+5581987654321");
  assertEquals(normalizePhone("81 6123-4567"), "+5581961234567");
  assertEquals(normalizePhone("+55 81 8765-4321"), "+5581987654321");
  assertEquals(normalizePhone("558187654321"), "+5581987654321");
});

Deno.test("normalizePhone: fixo BR (local de 2 a 5) fica como está", () => {
  assertEquals(normalizePhone("(81) 3456-7890"), "+558134567890");
  assertEquals(normalizePhone("11 2345-6789"), "+551123456789");
  assertEquals(normalizePhone("+55 (21) 5555-0000"), "+552155550000");
  assertEquals(normalizePhone("552134567890"), "+552134567890");
});

Deno.test("normalizePhone: celular com o 9, 0 de longa distância, 00 e internacional", () => {
  assertEquals(normalizePhone("81 98765-4321"), "+5581987654321");
  assertEquals(normalizePhone("(11) 91234-5678"), "+5511912345678");
  assertEquals(normalizePhone("081 98765-4321"), "+5581987654321");
  assertEquals(normalizePhone("0055 81 98765-4321"), "+5581987654321");
  assertEquals(normalizePhone("+1 (415) 555-2671"), "+14155552671");
  for (const bad of ["123", "(81) 1234-5678", "(81) 81234-5678", "(10) 98765-4321", "+", "abc", "+0 123456789"]) {
    assertEquals(normalizePhone(bad), null, bad);
  }
});

Deno.test("convertField: número BR e US, booleano, data DD/MM/AAAA e AAAA-MM-DD de dia que existe", () => {
  const cases: [FieldType, string, unknown][] = [
    ["text", "  Recife ", "Recife"],
    ["number", "1.234,5", 1234.5],
    ["number", "1,5", 1.5],
    ["number", "1234.5", 1234.5],
    ["number", "1,234.56", 1234.56],
    ["number", "-3", -3],
    ["number", "abc", null],
    ["boolean", "Sim", true],
    ["boolean", "não", false],
    ["boolean", "talvez", null],
    ["date", "31/12/2026", "2026-12-31"],
    ["date", "1/2/2026", "2026-02-01"],
    ["date", "2026-02-28", "2026-02-28"],
    ["date", "30/02/2026", null],
    ["date", "2026-13-01", null],
    ["date", "ontem", null],
  ];
  for (const [type, raw, expected] of cases) assertEquals(convertField(type, raw), expected, `${type} ${raw}`);
});

Deno.test("parseMapping: colunas dentro do arquivo, e-mail obrigatório", () => {
  assertEquals(parseMapping({ email: 0 }, 2), { email: 0, name: null, phone: null, tags: [], fields: [] });
  assertEquals(
    parseMapping({ email: 1, name: 0, phone: null, tags: [2], fields: [{ column: 3, key: "cidade" }] }, 4),
    { email: 1, name: 0, phone: null, tags: [2], fields: [{ column: 3, key: "cidade" }] },
  );
  for (
    const bad of [null, [], {}, { email: 2 }, { email: -1 }, { email: "0" }, { email: 0, name: 5 },
      { email: 0, tags: [9] }, { email: 0, fields: [{ column: 1 }] }, { email: 0, fields: [{ column: 1, key: "" }] }]
  ) {
    assertEquals(parseMapping(bad, 2), null, JSON.stringify(bad));
  }
  // até 50 colunas de tags e 50 campos
  const cols = Array.from({ length: 51 }, (_, i) => i + 1);
  assertEquals(parseMapping({ email: 0, tags: cols.slice(0, 50) }, 60)?.tags.length, 50);
  assertEquals(parseMapping({ email: 0, tags: cols }, 60), null);
  assertEquals(parseMapping({ email: 0, fields: cols.map((c) => ({ column: c, key: `f${c}` })) }, 60), null);
});

Deno.test("classify: inválido, repetido com outra caixa, avisos de telefone e campo, tags somadas sem repetir", async () => {
  const sheet = await sheetOf(
    "email;nome;fone;tags;lista;cidade;pontos\n" +
      "Ana@X.com;  Ana   Souza ;(81) 8765-4321;VIP, Clientes;vip|Black;Recife;1.234,5\n" +
      "nao-e-email;Bia;;;;;\n" +
      " ANA@x.com ;Ana 2;;;;;\n" +
      "caio@x.com;;123;;;;abc\n",
  );
  const types = new Map<string, FieldType>([["cidade", "text"], ["pontos", "number"]]);
  const mapping = parseMapping({
    email: 0,
    name: 1,
    phone: 2,
    tags: [3, 4],
    fields: [{ column: 5, key: "cidade" }, { column: 6, key: "pontos" }],
  }, 7)!;
  assertEquals(classify(sheet, mapping, types), [
    {
      email: "ana@x.com",
      name: "Ana Souza",
      phone: "+5581987654321",
      tags: ["VIP", "Clientes", "Black"],
      fields: { cidade: "Recife", pontos: 1234.5 },
      warnings: [],
    },
    { issue: "email_invalid" },
    { issue: "duplicate_in_file" },
    { email: "caio@x.com", name: null, phone: null, tags: [], fields: {}, warnings: ["phone_invalid", "field_invalid"] },
  ]);
  // campo que sumiu do workspace entre a prévia e a gravação: aviso, linha mantida
  const [first] = classify(sheet, mapping, new Map([["cidade", "text"]]));
  assertEquals("warnings" in first ? first.warnings : null, ["field_invalid"]);
});

Deno.test("classify: linha com mais colunas que o cabeçalho ignorada; separador sobrando em branco no fim não conta", async () => {
  const sheet = await sheetOf("email;nome\na@x.com;Ana;sobrando\nb@x.com;Bia;;\nc@x.com;Caio;  \n");
  const mapping = parseMapping({ email: 0, name: 1 }, 2)!;
  assertEquals(classify(sheet, mapping, new Map()).map((r) => "issue" in r ? r.issue : r.email), [
    "too_many_columns",
    "b@x.com",
    "c@x.com",
  ]);
});

Deno.test("classify: texto acima de 1.000, tag acima de 50 e mais de 50 tags por linha viram aviso", async () => {
  const tags = Array.from({ length: 52 }, (_, i) => `t${i}`).join(",");
  const sheet = await sheetOf(
    "email;nome;tags;obs\n" +
      `a@x.com;${"N".repeat(1001)};${"x".repeat(51)},VIP;${"o".repeat(1001)}\n` +
      `b@x.com;Bia;${tags};${"o".repeat(1000)}\n`,
  );
  const mapping = parseMapping({ email: 0, name: 1, tags: [2], fields: [{ column: 3, key: "obs" }] }, 4)!;
  const [a, b] = classify(sheet, mapping, new Map([["obs", "text"]]));
  assertEquals(a, {
    email: "a@x.com",
    name: null,
    phone: null,
    tags: ["VIP"],
    fields: {},
    warnings: ["name_invalid", "tag_invalid", "field_invalid"],
  });
  assertEquals("tags" in b ? [b.tags.length, b.tags[49], b.warnings, b.fields.obs] : null, [
    50,
    "t49",
    ["tags_limit"],
    "o".repeat(1000),
  ]);
});

// B28: a lista CSV da campanha de e-mail marca todos os contatos com a tag da lista ("lista-<campanha>-<data>")
Deno.test("B28 parseMapping: a tag fixa de 1 a 50 caracteres, espaços juntados; sem ela, o mapeamento de antes", () => {
  assertEquals(parseMapping({ email: 0, fixed_tag: "  lista-black   friday-2026-11-14 " }, 2), {
    email: 0,
    name: null,
    phone: null,
    tags: [],
    fields: [],
    fixed_tag: "lista-black friday-2026-11-14",
  });
  // ausente ou null: igual a antes (sem a chave, o que já está guardado nas importações não muda)
  assertEquals(Object.keys(parseMapping({ email: 0, fixed_tag: null }, 2)!), ["email", "name", "phone", "tags", "fields"]);
  for (const bad of ["", "   ", "x".repeat(51), "a,b", "a;b", "a|b", 5, ["lista"]]) {
    assertEquals(parseMapping({ email: 0, fixed_tag: bad }, 2), null, JSON.stringify(bad));
  }
  assertEquals(parseMapping({ email: 0, fixed_tag: "x".repeat(50) }, 2)?.fixed_tag, "x".repeat(50));
});

Deno.test("B28 classify: a tag fixa em toda linha válida, primeiro, sem repetir a da coluna; nunca sai pelo limite", async () => {
  const many = Array.from({ length: 52 }, (_, i) => `t${i}`).join(",");
  const sheet = await sheetOf(
    "email;tags\n" +
      "a@x.com;VIP\n" +
      "b@x.com;LISTA-BF\n" +
      "nao-e-email;VIP\n" +
      `c@x.com;${many}\n`,
  );
  const mapping = parseMapping({ email: 0, tags: [1], fixed_tag: "lista-bf" }, 2)!;
  const rows = classify(sheet, mapping, new Map());
  assertEquals(rows.slice(0, 3), [
    { email: "a@x.com", name: null, phone: null, tags: ["lista-bf", "VIP"], fields: {}, warnings: [] },
    { email: "b@x.com", name: null, phone: null, tags: ["lista-bf"], fields: {}, warnings: [] },
    { issue: "email_invalid" },
  ]);
  const c = rows[3];
  assertEquals("tags" in c ? [c.tags.length, c.tags[0], c.tags[49], c.warnings] : null, [50, "lista-bf", "t48", ["tags_limit"]]);
});

Deno.test("safeCell: =, +, -, @, tab e CR no começo saem com '", () => {
  for (const v of ["=1+1", "+5581987654321", "-2", "@SUM(A1)", "\tx", "\rx"]) assertEquals(safeCell(v), `'${v}`, v);
  for (const v of ["Ana", "a=b", "1+1", "", "'já"]) assertEquals(safeCell(v), v, v);
});

Deno.test("errorsCsv: linha curta completada e longa com o excedente na última coluna; todas com a mesma largura", async () => {
  const sheet = await sheetOf("email;nome;fone\na@x.com;Ana;1;extra;mais\nb@x.com\nc@x.com;Caio;2;;\n");
  const csv = errorsCsv(sheet, new Map([[1, ["too_many_columns"]], [2, ["email_invalid"]], [3, ["phone_invalid"]]]));
  const records = parse(csv.replace(/^﻿/, ""), { separator: ";" });
  assertEquals(records.map((r) => r.length), [4, 4, 4, 4]);
  assertEquals(records[1], ["Linha com mais colunas que o cabeçalho", "a@x.com", "Ana", "1;extra;mais"]);
  assertEquals(records[2], ["E-mail inválido", "b@x.com", "", ""]);
  assertEquals(records[3], ["Telefone inválido, importado sem o telefone", "c@x.com", "Caio", "2"]);
});

Deno.test("errorsCsv: motivo na 1ª coluna, linha original protegida contra fórmula, separador e BOM", async () => {
  const sheet = await sheetOf("email;nome;fone\nok@x.com;Ana;\n@ruim;=HYPERLINK(\"x\");-1\nb@x.com;Bia;+55 81\n");
  const csv = errorsCsv(sheet, new Map([[3, ["phone_invalid"]], [2, ["email_invalid"]]]));
  assertEquals(
    csv,
    "﻿motivo;email;nome;fone\r\n" +
      'E-mail inválido;\'@ruim;"\'=HYPERLINK(""x"")";\'-1\r\n' +
      "Telefone inválido, importado sem o telefone;b@x.com;Bia;'+55 81\r\n",
  );
});

Deno.test("B30 isReservedEmail: a mesma regra da manywolf.email_is_reserved (domínio reservado e subdomínios)", () => {
  const yes = ["a@example.com", "a@sub.example.org", "a@example.net", "a@x.test", "a@foo.invalid", "a@x.example",
    "a@foo.localhost", "a@localhost", "A@EXAMPLE.COM"];
  const no = ["a@gmail.com", "a@examples.com", "a@mytest.com", "a@example.com.br", "a@test.com", "sem-arroba",
    "a@notexample.com", "a@foo.mytest"];
  assertEquals(yes.map(isReservedEmail), yes.map(() => true));
  assertEquals(no.map(isReservedEmail), no.map(() => false));
});
