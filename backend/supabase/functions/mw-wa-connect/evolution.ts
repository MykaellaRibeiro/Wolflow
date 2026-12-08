// Cliente da Evolution API 2.3.7 (B4.1): só as chamadas do Manywolf, com a chave global no header apikey.
// Usado pelo mw-wa-connect (instância e QR) e pelo mw-job-worker (logout do número já conectado em outra conta):
// mudança aqui pede deploy dos dois. Sem retry na chamada: o front pede de novo e o worker repete pelo job.
// Só recebe instância lida de wa_accounts (o servidor pode ter instâncias de outros produtos). Corpo de resposta nunca
// vai para log: a criação devolve o token da instância e o QR.

export type EvolutionConfig = { url: string; apiKey: string; fetch: typeof fetch };
// status null: rede, timeout ou abort
export type EvolutionResponse = { status: number | null; body: unknown };

// eventos do webhook da instância como a criação recebe; no corpo do webhook chegam como connection.update etc.
// Fora: QRCODE_UPDATED (QR não se grava) e GROUPS_UPDATE (na 2.3.7 o nome aceito não casa com o emitido)
const WEBHOOK_EVENTS = [
  "CONNECTION_UPDATE",
  "MESSAGES_UPSERT",
  "SEND_MESSAGE",
  "MESSAGES_UPDATE",
  "GROUP_PARTICIPANTS_UPDATE",
  "GROUPS_UPSERT",
];

// webhook só da instância (o global não manda header); o segredo vai no header que o mw-wa-webhook confere
export function createInstance(
  cfg: EvolutionConfig,
  instance: string,
  webhook: { url: string; secret: string },
  signal?: AbortSignal,
): Promise<EvolutionResponse> {
  if (!webhook.secret) throw new Error("MW_EVOLUTION_WEBHOOK_SECRET ausente");
  return call(cfg, "POST", "/instance/create", signal, {
    instanceName: instance,
    integration: "WHATSAPP-BAILEYS",
    qrcode: true,
    // entradas e saídas de grupo dependem disto
    groupsIgnore: false,
    webhook: {
      enabled: true,
      url: webhook.url,
      byEvents: false,
      base64: false,
      headers: { "x-mw-wa-secret": webhook.secret },
      events: WEBHOOK_EVENTS,
    },
  });
}

// QR novo da instância que existe; open devolve só o estado; 404 quando a instância não existe
export function connectInstance(cfg: EvolutionConfig, instance: string, signal?: AbortSignal): Promise<EvolutionResponse> {
  return call(cfg, "GET", `/instance/connect/${encodeURIComponent(instance)}`, signal);
}

// 400 quando a instância não está conectada; 404 quando não existe
export function logoutInstance(cfg: EvolutionConfig, instance: string, signal?: AbortSignal): Promise<EvolutionResponse> {
  return call(cfg, "DELETE", `/instance/logout/${encodeURIComponent(instance)}`, signal);
}

// apaga a instância (B4.2j, remover número; só o mw-wa-connect usa); 404 quando não existe. Só instância mw- (as do
// Manywolf): o servidor pode ter instâncias de outros produtos
export function deleteInstance(cfg: EvolutionConfig, instance: string, signal?: AbortSignal): Promise<EvolutionResponse> {
  if (!instance.startsWith("mw-")) throw new Error("instância fora do prefixo mw-");
  return call(cfg, "DELETE", `/instance/delete/${encodeURIComponent(instance)}`, signal);
}

// QR (data URL) da criação ({ qrcode: { base64 } }) ou do connect ({ base64 })
export function qrBase64(body: unknown): string | null {
  const qr = isObj(body) && isObj(body.qrcode) ? body.qrcode : body;
  return isObj(qr) && typeof qr.base64 === "string" && qr.base64 !== "" ? qr.base64 : null;
}

// connect de instância já logada: { instance: { state: "open" } }
export function isOpen(body: unknown): boolean {
  return isObj(body) && isObj(body.instance) && body.instance.state === "open";
}

export function isOk(status: number | null): boolean {
  return status !== null && status >= 200 && status < 300;
}

export function isTransient(status: number | null): boolean {
  return status === null || status === 429 || status >= 500;
}

async function call(
  cfg: EvolutionConfig,
  method: string,
  path: string,
  signal: AbortSignal | undefined,
  body?: Record<string, unknown>,
): Promise<EvolutionResponse> {
  if (!cfg.url || !cfg.apiKey) throw new Error("MW_EVOLUTION_URL ou MW_EVOLUTION_API_KEY ausente");
  let res: Response;
  try {
    res = await cfg.fetch(`${cfg.url.replace(/\/+$/, "")}${path}`, {
      method,
      headers: body ? { apikey: cfg.apiKey, "content-type": "application/json" } : { apikey: cfg.apiKey },
      body: body ? JSON.stringify(body) : undefined,
      signal,
    });
  } catch {
    return { status: null, body: null };
  }
  const text = await res.text().catch(() => "");
  try {
    return { status: res.status, body: text ? JSON.parse(text) : null };
  } catch {
    return { status: res.status, body: null };
  }
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
