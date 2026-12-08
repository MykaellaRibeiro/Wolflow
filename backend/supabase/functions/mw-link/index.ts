// Links rastreados dos envios de grupo (B11; B11h: também pelo modo JSON da rota /l/ do front) e link de entrada dos
// grupos automáticos (B19a). Lógica em handler.ts; aqui
// só o cliente service_role (open_wa_link e open_wa_entry_link) e o log. Deploy com --no-verify-jwt: o link é aberto por
// qualquer pessoa, sem login.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler, type EntryResult, publicBase } from "./handler.ts";

// prazo da chamada ao banco: o clique espera no máximo isto antes do 503
const DB_CALL_MS = 5_000;

// B11h: quem chama o modo JSON (a rota /l/:code do front): o front publicado, o preview do Lovable e a origem do
// MW_LINK_BASE_URL, se for https (para a base trocada não quebrar os links). B39: mais a origem da base pública
// (MW_PUBLIC_BASE_URL); a lista é lida a cada pedido (trocar o secret vale sem deploy)
const FRONT_ORIGINS = [
  "https://wolflowv1.lovable.app",
  "https://id-preview--SEU_PROJECT_ID.lovable.app",
];
function linkOrigins(): string[] {
  const out = [...FRONT_ORIGINS];
  for (const raw of [Deno.env.get("MW_LINK_BASE_URL"), currentBase()]) {
    try {
      const u = new URL(raw ?? "");
      if (u.protocol === "https:" && !out.includes(u.origin)) out.push(u.origin);
    } catch {
      // sem a variável ou fora do formato: só as fixas
    }
  }
  return out;
}

// B39: a base pública de agora
function currentBase(): string | null {
  return publicBase(Deno.env.get("MW_PUBLIC_BASE_URL"), Deno.env.get("MW_LINK_BASE_URL"));
}

// B42 (W087): o IP de quem abre vira HMAC-SHA256 com o sal (MW_LINK_IP_SALT; sem ele, a chave service_role, que também é
// segredo), 32 hex; o IP puro nunca sai daqui nem vai para log ou banco
const IP_SALT = Deno.env.get("MW_LINK_IP_SALT") || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const IP_RE = /^[0-9A-Fa-f.:]{3,45}$/;
let ipKey: Promise<CryptoKey> | null = null;
async function ipHash(req: Request): Promise<string | null> {
  const raw = (req.headers.get("cf-connecting-ip") ?? req.headers.get("x-forwarded-for")?.split(",")[0] ??
    req.headers.get("x-real-ip") ?? "").trim();
  if (!IP_SALT || !IP_RE.test(raw)) return null;
  ipKey ??= crypto.subtle.importKey("raw", new TextEncoder().encode(IP_SALT), { name: "HMAC", hash: "SHA-256" }, false,
    ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", await ipKey, new TextEncoder().encode(raw)));
  return [...sig.slice(0, 16)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

const service = createClient(Deno.env.get("SUPABASE_URL") ?? "", Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(createHandler({
  async open(code, bot) {
    const { data, error } = await service.rpc("open_wa_link", { p_code: code, p_bot: bot })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    return typeof data === "string" ? data : null;
  },
  // B19a: link de entrada dos grupos automáticos (resposta conferida no handler)
  async openEntry(code, bot) {
    const { data, error } = await service.rpc("open_wa_entry_link", { p_code: code, p_bot: bot })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    return data && typeof data === "object" ? data as EntryResult : null;
  },
  // B39: os links públicos pelo nome (resposta conferida no handler)
  async openNamed(slug, name, bot) {
    const { data, error } = await service.rpc("open_wa_link_by_name", { p_slug: slug, p_name: name, p_bot: bot })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    return typeof data === "string" ? data : null;
  },
  async openEntryNamed(slug, name, bot) {
    const { data, error } = await service.rpc("open_wa_entry_by_name", { p_slug: slug, p_name: name, p_bot: bot })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    return data && typeof data === "object" ? data as EntryResult : null;
  },
  base: currentBase,
  // B42: a guarda por IP (o hash) e o miss do link não encontrado
  ipHash,
  async guard(hash, key) {
    const { data, error } = await service.rpc("public_link_guard", { p_ip_hash: hash, p_key: key })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    const d = data && typeof data === "object" ? data as Record<string, unknown> : {};
    return { blocked: d.blocked === true, repeat: d.repeat === true };
  },
  async miss(hash) {
    const { error } = await service.rpc("public_link_miss", { p_ip_hash: hash })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
  },
  log: (entry) => console.error(JSON.stringify(entry)),
  origins: linkOrigins,
}));
