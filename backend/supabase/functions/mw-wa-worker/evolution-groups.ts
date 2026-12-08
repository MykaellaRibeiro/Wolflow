// Cliente da Evolution API 2.3.7 para o mw-wa-worker (B4.2c): grupos, membros, nome do perfil e limpeza da instância.
// Arquivo próprio para não mudar mw-wa-connect/evolution.ts, que o mw-job-worker importa (docs/pendencias-tecnicas.md,
// B4.1). Chave global no header apikey; sem retry na chamada (o retry é do job). Corpo de resposta nunca vai para log:
// o fetchInstances devolve o token da instância.
// B4.2c4: membros pelo findGroupInfos (nome atual e membros do mesmo groupMetadata, sem cache, na 2.3.7); identidade
// do número no fetchInstances (ownerJid) e no fetchProfile (wuid e numberExists) pela mesma normalização do banco.
import { type EvolutionConfig, type EvolutionResponse, isOk } from "../mw-wa-connect/evolution.ts";

export { isOk };
export type { EvolutionResponse };

// timeouts por chamada; listar os grupos leva cerca de 20 s (decisão 009). now e signalFor só mudam no teste (duração
// da chamada e o prazo dela no relógio injetado)
export type GroupsConfig = EvolutionConfig & {
  timeoutMs?: number;
  longTimeoutMs?: number;
  now?: () => number;
  signalFor?: (ms: number) => AbortSignal;
};
// B4.2a2b: ms é a duração da chamada inteira (até ler o corpo); com status null, falha diz se foi o prazo da chamada
// (AbortSignal.timeout) ou qualquer outro erro (rede, conexão derrubada, corpo quebrado no meio). B4.2a2d: "grande" é
// corpo acima de MAX_RESPONSE_BYTES (a leitura para no teto e o resto é descartado)
export type GroupsResponse = EvolutionResponse & { falha?: "prazo" | "rede" | "grande"; ms: number };
// B4.2a2d: teto do corpo de qualquer resposta da Evolution. O maior é o fetchAllGroups com 500 grupos (teto do banco):
// cerca de 3 KB por grupo no pior caso (descrição de até 2048 caracteres, URL da foto, ids), ~1,5 MB; 8 MB dão mais de
// 5 vezes de folga e mantêm a memória limitada
export const MAX_RESPONSE_BYTES = 8_000_000;
export type WaGroup = {
  id: string;
  subject: string | null;
  size: number | null;
  announce: boolean | null;
  pictureUrl: string | null;
};

export const TIMEOUT_MS = 10_000;
// B4.2a2c: o fetchAllGroups da Evolution 2.3.7 busca a foto de cada grupo em sequência (tempo linear: 87 grupos levaram
// ~20 s num dia bom e mais de 30 s em 15/10); 120 s numa invocação dedicada (worker.ts, conta de tempo no laço)
export const LONG_TIMEOUT_MS = 120_000;
// a Evolution é compartilhada com outros produtos: só apaga instância do Manywolf
export const INSTANCE_PREFIX = "mw-";

// { instance: { instanceName, state } }; 404 quando a instância não existe
export function connectionState(cfg: GroupsConfig, instance: string): Promise<GroupsResponse> {
  return call(cfg, "GET", `/instance/connectionState/${enc(instance)}`, cfg.timeoutMs ?? TIMEOUT_MS);
}

const STATES = ["open", "close", "connecting"];

// null fora do formato (sem instance, sem instanceName ou com estado desconhecido); quem chama confere o instanceName
export function connectionInfo(body: unknown): { instanceName: string; state: string } | null {
  const inner = isObj(body) && isObj(body.instance) ? body.instance : null;
  if (typeof inner?.instanceName !== "string" || typeof inner.state !== "string" || !STATES.includes(inner.state)) {
    return null;
  }
  return { instanceName: inner.instanceName, state: inner.state };
}

export function fetchAllGroups(cfg: GroupsConfig, instance: string): Promise<GroupsResponse> {
  return call(cfg, "GET", `/group/fetchAllGroups/${enc(instance)}?getParticipants=false`,
    cfg.longTimeoutMs ?? LONG_TIMEOUT_MS);
}

// { id, subject, ..., participants }: o groupMetadata direto do WhatsApp; 200 com corpo null ou 404 sem o grupo
export function findGroupInfos(cfg: GroupsConfig, instance: string, groupJid: string): Promise<GroupsResponse> {
  return call(cfg, "GET", `/group/findGroupInfos/${enc(instance)}?groupJid=${encodeURIComponent(groupJid)}`,
    cfg.timeoutMs ?? TIMEOUT_MS);
}

// sempre com instanceName: a resposta ainda é conferida por instanceProfile
export function fetchInstances(cfg: GroupsConfig, instance: string): Promise<GroupsResponse> {
  return call(cfg, "GET", `/instance/fetchInstances?instanceName=${enc(instance)}`, cfg.timeoutMs ?? TIMEOUT_MS);
}

export function fetchProfile(cfg: GroupsConfig, instance: string, number: string): Promise<GroupsResponse> {
  return call(cfg, "POST", `/chat/fetchProfile/${enc(instance)}`, cfg.timeoutMs ?? TIMEOUT_MS, { number });
}

// B4.2g: envio de uma mensagem a um grupo (sendText, sendMedia, sendWhatsAppAudio ou, B9, sendPoll), sem retry na
// chamada; o prazo é o de envio (30 s) ou o do teste. 201 com { key: { id } } quando o WhatsApp aceitou
export const SEND_TIMEOUT_MS = 30_000;
export type SendEndpoint = "sendText" | "sendMedia" | "sendWhatsAppAudio" | "sendPoll";
export function sendMessage(
  cfg: GroupsConfig,
  instance: string,
  endpoint: SendEndpoint,
  body: Record<string, unknown>,
): Promise<GroupsResponse> {
  return call(cfg, "POST", `/message/${endpoint}/${enc(instance)}`, cfg.timeoutMs ?? SEND_TIMEOUT_MS, body);
}

// B19a: grupos automáticos (rotas da 2.3.7, conferidas no código da tag). create: 201 com o groupMetadata (id, subject,
// participants); participants é obrigatório na Evolution, mas número fora do WhatsApp é descartado por ela; a descrição
// vai na mesma chamada, a foto não. Sem retry na chamada e nunca encurtado: a tentativa já está gravada e a falta de
// resposta vira unknown
export const CREATE_TIMEOUT_MS = 30_000;
export type CreateGroupBody = {
  subject: string;
  participants: string[];
  description?: string;
  promoteParticipants?: boolean;
};
export function createGroup(cfg: GroupsConfig, instance: string, body: CreateGroupBody): Promise<GroupsResponse> {
  return call(cfg, "POST", `/group/create/${enc(instance)}`, cfg.timeoutMs ?? CREATE_TIMEOUT_MS, body);
}

// { inviteUrl, inviteCode }: o código é segredo do grupo (nunca em log); 404 sem o grupo ou sem o número como admin
export function inviteCode(cfg: GroupsConfig, instance: string, groupJid: string): Promise<GroupsResponse> {
  return call(cfg, "GET", `/group/inviteCode/${enc(instance)}?groupJid=${encodeURIComponent(groupJid)}`,
    cfg.timeoutMs ?? TIMEOUT_MS);
}

// regras: announcement (só admins enviam), not_announcement, locked (só admins editam) ou unlocked
export type GroupSetting = "announcement" | "not_announcement" | "locked" | "unlocked";
export function updateGroupSetting(
  cfg: GroupsConfig,
  instance: string,
  groupJid: string,
  action: GroupSetting,
): Promise<GroupsResponse> {
  return call(cfg, "POST", `/group/updateSetting/${enc(instance)}`, cfg.timeoutMs ?? TIMEOUT_MS, { groupJid, action });
}

// image: URL (a Evolution baixa) ou base64; erro de imagem volta 500
export function updateGroupPicture(
  cfg: GroupsConfig,
  instance: string,
  groupJid: string,
  image: string,
): Promise<GroupsResponse> {
  return call(cfg, "POST", `/group/updateGroupPicture/${enc(instance)}`, cfg.timeoutMs ?? TIMEOUT_MS, { groupJid, image });
}

// jid do grupo criado (só o formato de grupo); null fora dele
export function createdGroupJid(body: unknown): string | null {
  return isObj(body) && typeof body.id === "string" && /^[0-9]+(-[0-9]+)?@g\.us$/.test(body.id) ? body.id : null;
}

// código do convite (o mesmo formato que o banco aceita); null fora dele
export function inviteCodeOf(body: unknown): string | null {
  return isObj(body) && typeof body.inviteCode === "string" && /^[A-Za-z0-9]{16,32}$/.test(body.inviteCode)
    ? body.inviteCode
    : null;
}

// 200 apagou, 404 não existe
export function deleteInstance(cfg: GroupsConfig, instance: string): Promise<GroupsResponse> {
  if (!instance.startsWith(INSTANCE_PREFIX)) throw new Error("instância fora do prefixo mw-");
  return call(cfg, "DELETE", `/instance/delete/${enc(instance)}`, cfg.timeoutMs ?? TIMEOUT_MS);
}

// lista do fetchAllGroups (lista direto ou { groups }); null fora do formato. Só os campos que a
// apply_wa_group_sync usa
export function parseGroups(body: unknown): WaGroup[] | null {
  const list = Array.isArray(body) ? body : isObj(body) && Array.isArray(body.groups) ? body.groups : null;
  if (!list) return null;
  return list.filter(isObj).filter((g) => typeof g.id === "string" && g.id.endsWith("@g.us")).map((g) => ({
    id: g.id as string,
    subject: typeof g.subject === "string" ? g.subject : null,
    size: typeof g.size === "number" ? g.size : null,
    announce: typeof g.announce === "boolean" ? g.announce : null,
    pictureUrl: typeof g.pictureUrl === "string" ? g.pictureUrl : null,
  }));
}

// { participants: [...] }; null fora do formato. Jid em texto fica como veio; objeto só com os campos que a
// apply_wa_group_members usa
export function parseParticipants(body: unknown): unknown[] | null {
  const list = isObj(body) && Array.isArray(body.participants) ? body.participants : null;
  if (!list) return null;
  return list.flatMap((p: unknown): unknown[] => {
    if (typeof p === "string") return p === "" ? [] : [p];
    if (!isObj(p) || typeof p.id !== "string" || p.id === "") return [];
    const out: Record<string, unknown> = { id: p.id };
    for (const k of ["phoneNumber", "admin", "isAdmin", "isSuperAdmin"]) if (k in p) out[k] = p[k];
    return [out];
  });
}

// findGroupInfos: null fora do formato (sem id texto ou sem participants lista); o subject vem como veio (texto ou
// null) para quem chama conferir o prefixo, e os participantes pelo parseParticipants
export function groupInfo(body: unknown): { id: string; subject: string | null; participants: unknown[] } | null {
  if (!isObj(body) || typeof body.id !== "string") return null;
  const participants = parseParticipants(body);
  if (!participants) return null;
  return { id: body.id, subject: typeof body.subject === "string" ? body.subject : null, participants };
}

// fetchInstances: null fora do formato (não é lista); senão quantas instâncias com o nome pedido vieram e, com
// exatamente uma, o nome do perfil e o número dela (ownerJid normalizado; null se ausente ou fora do formato);
// qualquer outra da lista é descartada. v2 traz name, profileName e ownerJid no topo, versões antigas dentro de instance
export function instanceProfile(
  body: unknown,
  instance: string,
): { matches: number; name: string | null; phone: string | null } | null {
  if (!Array.isArray(body)) return null;
  const mine = body.filter(isObj).filter((i) => {
    const inner = isObj(i.instance) ? i.instance : null;
    return (i.name ?? inner?.instanceName) === instance;
  });
  if (mine.length !== 1) return { matches: mine.length, name: null, phone: null };
  const inner = isObj(mine[0].instance) ? mine[0].instance : null;
  return {
    matches: 1,
    name: cleanName(mine[0].profileName ?? inner?.profileName),
    phone: phoneOf(mine[0].ownerJid ?? inner?.owner),
  };
}

// fetchProfile com número: { wuid, name, numberExists, ... }; null fora do formato. phone é o wuid normalizado (null
// se ausente ou fora do formato); a falha interna da Evolution devolve sem numberExists
export function profileIdentity(
  body: unknown,
): { phone: string | null; numberExists: boolean; name: string | null } | null {
  if (!isObj(body)) return null;
  return { phone: phoneOf(body.wuid), numberExists: body.numberExists === true, name: cleanName(body.name) };
}

// mesma normalização do banco (c_phone da ingest_wa_event, 20261016120000:136): só os dígitos do jid
const PHONE_RE = /^([0-9]{8,15})(?::[0-9]+)?(?:@s\.whatsapp\.net)?$/;

function phoneOf(value: unknown): string | null {
  return typeof value === "string" ? PHONE_RE.exec(value)?.[1] ?? null : null;
}

function cleanName(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value.trim() : null;
}

// status null: rede, timeout ou abort (também no meio da leitura do corpo)
async function call(
  cfg: GroupsConfig,
  method: string,
  path: string,
  timeoutMs: number,
  body?: Record<string, unknown>,
): Promise<GroupsResponse> {
  if (!cfg.url || !cfg.apiKey) throw new Error("MW_EVOLUTION_URL ou MW_EVOLUTION_API_KEY ausente");
  const now = cfg.now ?? Date.now;
  const start = now();
  // o único que aborta este signal é o prazo da chamada (também durante a leitura do corpo): abortado = prazo estourado;
  // qualquer outra exceção = rede
  const signal = cfg.signalFor ? cfg.signalFor(timeoutMs) : AbortSignal.timeout(timeoutMs);
  let text: string | null;
  let status: number;
  try {
    const res = await cfg.fetch(`${cfg.url.replace(/\/+$/, "")}${path}`, {
      method,
      headers: body ? { apikey: cfg.apiKey, "content-type": "application/json" } : { apikey: cfg.apiKey },
      body: body ? JSON.stringify(body) : undefined,
      signal,
    });
    status = res.status;
    text = await readCapped(res, MAX_RESPONSE_BYTES);
  } catch {
    return { status: null, body: null, falha: signal.aborted ? "prazo" : "rede", ms: now() - start };
  }
  const ms = now() - start;
  if (text === null) return { status: null, body: null, falha: "grande", ms };
  try {
    return { status, body: text ? JSON.parse(text) : null, ms };
  } catch {
    return { status, body: null, ms };
  }
}

// B4.2a2d: corpo até o teto, em pedaços (memória limitada ao teto); acima dele, null e o resto é descartado com o
// cancel, sem esperar. O prazo é o do signal do fetch, que aborta a leitura também
export async function readCapped(res: Response, maxBytes: number): Promise<string | null> {
  if (!res.body) return "";
  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      reader.cancel().catch(() => {});
      return null;
    }
    text += decoder.decode(value, { stream: true });
  }
  return text + decoder.decode();
}

function enc(instance: string): string {
  return encodeURIComponent(instance);
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
