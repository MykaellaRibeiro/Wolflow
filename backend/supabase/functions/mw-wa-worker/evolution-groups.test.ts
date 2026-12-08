import { assertEquals, assertRejects, assertThrows } from "jsr:@std/assert@1";
import {
  connectionState,
  deleteInstance,
  fetchAllGroups,
  fetchInstances,
  fetchProfile,
  findGroupInfos,
  groupInfo,
  type GroupsConfig,
  parseGroups,
  parseParticipants,
  connectionInfo,
  instanceProfile,
  profileIdentity,
} from "./evolution-groups.ts";

const INSTANCE = "mw-11111111-1111-4111-8111-111111111111";
const KEY = "CHAVE-GLOBAL-de-teste";
type Seen = { url: string; method: string; headers: Record<string, string>; body: string | null };

function cfg(reply: (seen: Seen, signal: AbortSignal) => Promise<Response> | Response, extra: Partial<GroupsConfig> = {}) {
  const seen: Seen[] = [];
  const c: GroupsConfig = {
    url: "https://evo.exemplo.com/",
    apiKey: KEY,
    fetch: (input, init) => {
      const s: Seen = {
        url: String(input),
        method: init?.method ?? "GET",
        headers: init?.headers as Record<string, string>,
        body: typeof init?.body === "string" ? init.body : null,
      };
      seen.push(s);
      return Promise.resolve(reply(s, init?.signal as AbortSignal));
    },
    ...extra,
  };
  return { c, seen };
}
const json = (status: number, body: unknown) => () => new Response(JSON.stringify(body), { status });

Deno.test("rotas, método, apikey e corpo de cada chamada", async () => {
  const { c, seen } = cfg(json(200, {}));
  await fetchAllGroups(c, INSTANCE);
  await findGroupInfos(c, INSTANCE, "120363000000000001@g.us");
  await fetchInstances(c, INSTANCE);
  await fetchProfile(c, INSTANCE, "5581999999999");
  await deleteInstance(c, INSTANCE);
  assertEquals(seen.map((s) => `${s.method} ${s.url}`), [
    `GET https://evo.exemplo.com/group/fetchAllGroups/${INSTANCE}?getParticipants=false`,
    `GET https://evo.exemplo.com/group/findGroupInfos/${INSTANCE}?groupJid=120363000000000001%40g.us`,
    `GET https://evo.exemplo.com/instance/fetchInstances?instanceName=${INSTANCE}`,
    `POST https://evo.exemplo.com/chat/fetchProfile/${INSTANCE}`,
    `DELETE https://evo.exemplo.com/instance/delete/${INSTANCE}`,
  ]);
  assertEquals(seen.every((s) => s.headers.apikey === KEY), true);
  assertEquals(seen[3].headers["content-type"], "application/json");
  assertEquals(seen[3].body, JSON.stringify({ number: "5581999999999" }));
  assertEquals(seen.filter((s) => s.body !== null).length, 1);
});

Deno.test("connectionState: rota, apikey e estado", async () => {
  const { c, seen } = cfg(json(200, { instance: { instanceName: INSTANCE, state: "open" } }));
  const res = await connectionState(c, INSTANCE);
  assertEquals(`${seen[0].method} ${seen[0].url}`, `GET https://evo.exemplo.com/instance/connectionState/${INSTANCE}`);
  assertEquals(seen[0].headers.apikey, KEY);
  assertEquals(connectionInfo(res.body), { instanceName: INSTANCE, state: "open" });
  assertEquals(connectionInfo({ instance: { instanceName: INSTANCE, state: "close" } })?.state, "close");
  assertEquals(connectionInfo({ instance: { instanceName: INSTANCE, state: "connecting" } })?.state, "connecting");
  // fora do formato: sem instanceName, sem estado, estado desconhecido, sem instance
  assertEquals(connectionInfo({ instance: { state: "open" } }), null);
  assertEquals(connectionInfo({ instance: { instanceName: INSTANCE } }), null);
  assertEquals(connectionInfo({ instance: { instanceName: INSTANCE, state: "aberto" } }), null);
  assertEquals(connectionInfo({ state: "open" }), null);
  assertEquals(connectionInfo(null), null);
});

Deno.test("delete recusa instância fora do prefixo mw- sem chamar", () => {
  const { c, seen } = cfg(json(200, {}));
  assertThrows(() => deleteInstance(c, "outro-produto-1"), Error, "prefixo mw-");
  assertEquals(seen.length, 0);
});

Deno.test("rede, timeout e corpo que não é JSON (B4.2a2b: rede e prazo separados)", async () => {
  const rede = cfg(() => Promise.reject(new TypeError("falha de rede")), { now: () => 0 });
  assertEquals(await fetchAllGroups(rede.c, INSTANCE), { status: null, body: null, falha: "rede", ms: 0 });

  const lento = cfg((_s, signal) =>
    new Promise((_resolve, reject) => signal.addEventListener("abort", () => reject(signal.reason))), {
    timeoutMs: 20,
    longTimeoutMs: 20,
    now: () => 0,
  });
  assertEquals(await fetchAllGroups(lento.c, INSTANCE), { status: null, body: null, falha: "prazo", ms: 0 });
  assertEquals(await fetchInstances(lento.c, INSTANCE), { status: null, body: null, falha: "prazo", ms: 0 });

  const html = cfg(() => new Response("<html>erro</html>", { status: 502 }), { now: () => 0 });
  assertEquals(await fetchAllGroups(html.c, INSTANCE), { status: 502, body: null, ms: 0 });
});

// relógio falso: anda `passo` ms a cada leitura (início e fim da chamada)
function stepping(passo: number): () => number {
  let t = 1_000;
  return () => (t += passo);
}

Deno.test("B4.2a2b: duração da chamada inteira em ms; sucesso sem falha", async () => {
  const ok = cfg(json(200, [{ id: "1@g.us", subject: "MW teste 1" }]), { now: stepping(250) });
  const r = await fetchAllGroups(ok.c, INSTANCE);
  assertEquals([r.status, r.ms, r.falha], [200, 250, undefined]);
});

Deno.test("B4.2a2b: prazo estourado no meio da leitura do corpo é prazo; corpo quebrado sem o prazo é rede", async () => {
  // a resposta chega, mas o corpo só termina depois do prazo: o abort do signal quebra a leitura
  const corpoLento = cfg((_s, signal) =>
    new Response(new ReadableStream({
      start(ctl) {
        signal.addEventListener("abort", () => ctl.error(signal.reason));
      },
    }), { status: 200 }), { longTimeoutMs: 20, now: stepping(20) });
  assertEquals((await fetchAllGroups(corpoLento.c, INSTANCE)).falha, "prazo");
  // o corpo quebra antes do prazo (conexão derrubada): rede
  const corpoQuebrado = cfg(() =>
    new Response(new ReadableStream({
      start(ctl) {
        ctl.error(new TypeError("conexão derrubada"));
      },
    }), { status: 200 }), { longTimeoutMs: 5_000, now: stepping(1) });
  const r = await fetchAllGroups(corpoQuebrado.c, INSTANCE);
  assertEquals([r.status, r.falha, r.ms], [null, "rede", 1]);
});

Deno.test("B4.2a2b: erro de rede logo de cara não é prazo, mesmo com prazo curto", async () => {
  const rede = cfg(() => Promise.reject(new TypeError("connection reset")), { longTimeoutMs: 1, now: stepping(3) });
  const r = await fetchAllGroups(rede.c, INSTANCE);
  assertEquals([r.status, r.falha, r.ms], [null, "rede", 3]);
});

Deno.test("sem url ou chave falha antes de chamar", async () => {
  const { c, seen } = cfg(json(200, {}), { apiKey: "" });
  await assertRejects(() => fetchAllGroups(c, INSTANCE), Error, "MW_EVOLUTION");
  assertEquals(seen.length, 0);
});

Deno.test("parseGroups: lista direto ou { groups }, só @g.us e só os campos usados", () => {
  const g = {
    id: "1203@g.us",
    subject: "MW teste 1",
    size: 3,
    announce: false,
    pictureUrl: "https://pps.whatsapp.net/x",
    owner: "dono@s.whatsapp.net",
    participants: [],
  };
  assertEquals(parseGroups([g, { id: "x" }, "texto", { subject: "sem id" }]), [
    { id: "1203@g.us", subject: "MW teste 1", size: 3, announce: false, pictureUrl: "https://pps.whatsapp.net/x" },
  ]);
  assertEquals(parseGroups({ groups: [{ id: "9@g.us", size: "3" }] }), [
    { id: "9@g.us", subject: null, size: null, announce: null, pictureUrl: null },
  ]);
  assertEquals(parseGroups([]), []);
  assertEquals(parseGroups({ erro: 1 }), null);
  assertEquals(parseGroups(null), null);
});

Deno.test("parseParticipants: objeto só com os campos usados, texto como veio", () => {
  assertEquals(parseParticipants({
    participants: [
      { id: "1@lid", phoneNumber: "5581@s.whatsapp.net", admin: null, isAdmin: false, isSuperAdmin: false, name: "x" },
      { id: "2@s.whatsapp.net", isAdmin: true },
      "3@s.whatsapp.net",
      "",
      { semId: true },
      7,
    ],
  }), [
    { id: "1@lid", phoneNumber: "5581@s.whatsapp.net", admin: null, isAdmin: false, isSuperAdmin: false },
    { id: "2@s.whatsapp.net", isAdmin: true },
    "3@s.whatsapp.net",
  ]);
  assertEquals(parseParticipants({ participants: [] }), []);
  assertEquals(parseParticipants([{ id: "1@lid" }]), null);
  assertEquals(parseParticipants(null), null);
});
Deno.test("groupInfo: id, nome como veio e participantes pelo parseParticipants; fora do formato null", () => {
  assertEquals(groupInfo({
    id: "1203@g.us",
    subject: "MW teste 1",
    owner: "dono@s.whatsapp.net",
    desc: "x",
    participants: [{ id: "1@lid", phoneNumber: "5581@s.whatsapp.net", admin: "admin", imgUrl: "y" }, "2@s.whatsapp.net"],
  }), {
    id: "1203@g.us",
    subject: "MW teste 1",
    participants: [{ id: "1@lid", phoneNumber: "5581@s.whatsapp.net", admin: "admin" }, "2@s.whatsapp.net"],
  });
  assertEquals(groupInfo({ id: "1203@g.us", subject: 7, participants: [] }), {
    id: "1203@g.us",
    subject: null,
    participants: [],
  });
  assertEquals(groupInfo({ id: "1203@g.us", subject: "MW teste 1" }), null);
  assertEquals(groupInfo({ subject: "MW teste 1", participants: [] }), null);
  assertEquals(groupInfo([{ id: "1203@g.us", participants: [] }]), null);
  assertEquals(groupInfo(null), null);
});

Deno.test("instanceProfile: só a instância pedida, com o número do ownerJid; a outra é descartada", () => {
  const outra = { name: "mw-outra", profileName: "Outra Loja", token: "TOKEN-DA-OUTRA", ownerJid: "5511900001111@s.whatsapp.net" };
  const minha = { name: INSTANCE, profileName: " Loja Teste ", token: "TOKEN-DA-MINHA", ownerJid: "5581999999999@s.whatsapp.net" };
  assertEquals(instanceProfile([outra, minha], INSTANCE), { matches: 1, name: "Loja Teste", phone: "5581999999999" });
  assertEquals(instanceProfile([outra], INSTANCE), { matches: 0, name: null, phone: null });
  // a mesma instância duas vezes: sem certeza, sem nome nem número
  assertEquals(instanceProfile([minha, minha], INSTANCE), { matches: 2, name: null, phone: null });
  // formato antigo
  assertEquals(
    instanceProfile([{ instance: { instanceName: INSTANCE, profileName: "Antiga", owner: "5581999999999@s.whatsapp.net" } }], INSTANCE),
    { matches: 1, name: "Antiga", phone: "5581999999999" },
  );
  // ownerJid ausente ou fora do formato: sem número
  assertEquals(instanceProfile([{ name: INSTANCE, profileName: "  " }], INSTANCE), { matches: 1, name: null, phone: null });
  assertEquals(instanceProfile([{ name: INSTANCE, ownerJid: "1234@lid" }], INSTANCE)?.phone, null);
  assertEquals(instanceProfile([{ name: INSTANCE, ownerJid: 5581999999999 }], INSTANCE)?.phone, null);
  assertEquals(instanceProfile({ name: INSTANCE, profileName: "x" }, INSTANCE), null);
});

Deno.test("profileIdentity: número do wuid, numberExists só true e nome limpo", () => {
  assertEquals(profileIdentity({ wuid: "5581999999999@s.whatsapp.net", numberExists: true, name: " Perfil " }), {
    phone: "5581999999999",
    numberExists: true,
    name: "Perfil",
  });
  assertEquals(profileIdentity({ wuid: "5581999999999:12@s.whatsapp.net", numberExists: "true", name: "" }), {
    phone: "5581999999999",
    numberExists: false,
    name: null,
  });
  assertEquals(profileIdentity({ wuid: "1234@lid" })?.phone, null);
  assertEquals(profileIdentity({})?.phone, null);
  assertEquals(profileIdentity([]), null);
  assertEquals(profileIdentity(null), null);
});
