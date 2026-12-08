// Verificação da equipe Wolf (B38, 20270176120000), com banco e envio injetados para teste. Chamada pela tela com o JWT
// do usuário; deploy com --no-verify-jwt (o login é conferido aqui, como na mw-email-send-test).
// - Corpo { action: "send" } ou { action: "confirm", code: "12345678" }, lido até o fim pelo readJson (1 MB, prazo
//   absoluto de 60 s desde a entrada, 408).
// - O usuário vem só do JWT (nunca do corpo); o e-mail vem de auth.users pelo banco (wolf_staff_code_issue e
//   wolf_staff_code_confirm, só service_role), que decide tudo: @wolfgestao.com, bloqueio, 3 códigos por hora, prazo de
//   10 min e 5 tentativas. Só o hash do código fica gravado.
// - send: o código sai por e-mail (Resend, remetente contato@news.wolfaceleradora.com), fora das travas do envio de
//   campanha. Já verificado: nada sai. Falha do Resend: 502 (o código conta nos 3 por hora).
// - confirm: o resultado do banco vira o texto da tela; errado diz quantas tentativas restam.
// - Log só com requestId, ação e códigos: nunca o código, o e-mail nem o JWT.
// - B42 (auditoria W084): código de 8 dígitos (o banco compara em tempo constante); no máximo 30 códigos por hora no
//   projeto todo (global_limit: 429 e o alerta no log só com o domínio e o hash do e-mail que o banco devolve); depois
//   de 3 códigos travados por erro, 24 h sem código novo (cooldown: 429).
// - B42b: aceita código de 6 OU 8 dígitos (sai antes do apply, quando o banco ainda emite 6; depois dele só 8, e os 2
//   continuam aceitos até a próxima etapa). No 3º código travado o banco bloqueia a pessoa (confirm: blocked → 403);
//   o cooldown continua tratado (o banco da B42 sem a B42b ainda o devolve). E-mail que não saiu: o código é anulado
//   na hora pela wolf_staff_code_void (falha da anulação só vai para o log; a resposta é o mesmo 502).
import { BODY_DEADLINE_MS, corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Mail = { to: string; subject: string; text: string; html: string };
export type Deps = {
  // id do usuário do JWT (auth.getUser); null quando o token não vale
  userId(jwt: string): Promise<string | null>;
  // service_role: wolf_staff_code_issue e wolf_staff_code_confirm
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  // 1 e-mail pelo Resend, sem retry; code é o motivo da falha para o log (http_<status>, rede)
  sendMail(mail: Mail): Promise<{ ok: boolean; code: string }>;
  hasResendKey: boolean;
  log(entry: Record<string, unknown>): void;
  // relógio do prazo de leitura do corpo (o teste injeta); padrão Date.now
  now?: () => number;
};

export const SUBJECT = "Seu código de acesso ao WolFlow";
export const MSG = {
  method: "Método não permitido.",
  login: "Faça login para continuar.",
  invalid: "Requisição inválida.",
  slow: "A requisição demorou demais.",
  tooLarge: "A requisição passa de 1 MB.",
  code: "Digite os números do código que chegou no seu e-mail.",
  staff: "Acesso só para a equipe Wolf.",
  limit: "Limite de 3 códigos por hora atingido. Tente de novo mais tarde.",
  globalLimit: "Muitos pedidos de código agora. Tente de novo em alguns minutos.",
  cooldown: "Código bloqueado por erros demais. Peça um código novo depois de 24 horas.",
  provider: "Não foi possível enviar o código agora. Tente de novo em instantes.",
  locked: "Código bloqueado depois de 5 tentativas erradas. Peça um código novo.",
  blocked: "Acesso bloqueado depois de 3 códigos travados. Peça para alguém da equipe Wolf liberar.",
  expired: "Código vencido. Peça um código novo.",
  noCode: "Peça um código novo.",
  internal: "Não foi possível concluir agora. Tente de novo.",
};
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// B42b: 6 (o banco antes do apply) ou 8 dígitos
const CODE_RE = /^(?:[0-9]{6}|[0-9]{8})$/;
const EMAIL_RE = /^[^\s@<>",;]+@wolfgestao\.com$/;

export function wrongText(left: number): string {
  return left === 1 ? "Código errado. Resta 1 tentativa." : `Código errado. Restam ${left} tentativas.`;
}

export function mailFor(to: string, code: string): Mail {
  const text = `Seu código de acesso ao WolFlow: ${code}\n\nEle vale por 10 minutos. Se você não pediu este código, ` +
    "ignore este e-mail.";
  const html = `<p>Seu código de acesso ao WolFlow:</p><p style="font-size:24px;font-weight:bold;letter-spacing:4px">` +
    `${code}</p><p>Ele vale por 10 minutos. Se você não pediu este código, ignore este e-mail.</p>`;
  return { to, subject: SUBJECT, text, html };
}

type Input = { action: "send" } | { action: "confirm"; code: string };

function parseInput(value: unknown): Input | null {
  if (!isObj(value)) return null;
  if (value.action === "send") return { action: "send" };
  if (value.action === "confirm" && typeof value.code === "string" && value.code.length <= 20) {
    return { action: "confirm", code: value.code.trim() };
  }
  return null;
}

// erro do banco com texto conhecido: 42501 → 403, 53400 → 429, 22023 → 400; o resto sobe (500)
function dbError(error: unknown, cors: Record<string, string>): Response {
  const code = isObj(error) && typeof error.code === "string" ? error.code : "";
  if (code === "42501") return json({ error: MSG.staff }, 403, cors);
  if (code === "53400") return json({ error: MSG.limit }, 429, cors);
  if (code === "22023") return json({ error: MSG.code }, 400, cors);
  throw error;
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const now = deps.now ?? Date.now;
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: MSG.method }, 405, { ...cors, Allow: "POST, OPTIONS" });

    const requestId = crypto.randomUUID();
    let action = "?";
    try {
      const body = await readJson(req, Math.max(0, deadlineAt - now()));
      if (body.status === 408) return json({ error: MSG.slow }, 408, cors);
      if (body.status === 413) return json({ error: MSG.tooLarge }, 413, cors);
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      const user = jwt ? await deps.userId(jwt) : null;
      if (!user || !UUID_RE.test(user)) return json({ error: MSG.login }, 401, cors);
      const input = body.status === 200 ? parseInput(body.value) : null;
      if (!input) return json({ error: MSG.invalid }, 400, cors);
      action = input.action;

      if (input.action === "confirm") {
        if (!CODE_RE.test(input.code)) return json({ error: MSG.code }, 400, cors);
        const res = await deps.rpc("wolf_staff_code_confirm", { p_user_id: user, p_code: input.code });
        if (res.error) return dbError(res.error, cors);
        const status = isObj(res.data) ? res.data.status : null;
        deps.log({ msg: "mw-staff-verify: confirm", requestId, resultado: typeof status === "string" ? status : "?" });
        if (status === "verified") return json({ verificado: true }, 200, cors);
        if (status === "locked") return json({ error: MSG.locked, motivo: "locked" }, 400, cors);
        // B42b: o 3º código travado bloqueou a pessoa
        if (status === "blocked") return json({ error: MSG.blocked, motivo: "blocked" }, 403, cors);
        if (status === "expired") return json({ error: MSG.expired, motivo: "expired" }, 400, cors);
        if (status === "no_code") return json({ error: MSG.noCode, motivo: "no_code" }, 400, cors);
        const left = isObj(res.data) ? res.data.restantes : null;
        if (status === "wrong" && typeof left === "number" && Number.isInteger(left) && left >= 1 && left <= 4) {
          return json({ error: wrongText(left), motivo: "wrong", restantes: left }, 400, cors);
        }
        throw new Error("wolf_staff_code_confirm fora do formato");
      }

      // send: sem a chave do Resend, nenhum código é gerado
      if (!deps.hasResendKey) {
        deps.log({ msg: "mw-staff-verify: configuração ausente", requestId, codigo: "config" });
        return json({ error: MSG.internal }, 500, cors);
      }
      const res = await deps.rpc("wolf_staff_code_issue", { p_user_id: user });
      if (res.error) return dbError(res.error, cors);
      const data = res.data;
      // B42: o teto do projeto (o alerta só com o domínio e o hash) e as 24 h depois de 3 códigos travados
      if (isObj(data) && data.status === "global_limit") {
        const domain = typeof data.email_domain === "string" && /^[a-z0-9.-]{1,255}$/.test(data.email_domain)
          ? data.email_domain
          : "?";
        const hash = typeof data.email_hash === "string" && /^[0-9a-f]{16}$/.test(data.email_hash) ? data.email_hash : "?";
        deps.log({ msg: "mw-staff-verify: alerta", requestId, alerta: "limite_global", dominio: domain, hash });
        return json({ error: MSG.globalLimit, motivo: "global_limit" }, 429, cors);
      }
      if (isObj(data) && data.status === "cooldown") {
        deps.log({ msg: "mw-staff-verify: send", requestId, resultado: "cooldown" });
        return json({ error: MSG.cooldown, motivo: "cooldown" }, 429, cors);
      }
      if (isObj(data) && data.status === "verified") {
        deps.log({ msg: "mw-staff-verify: send", requestId, resultado: "verified" });
        return json({ verificado: true, enviado: false }, 200, cors);
      }
      if (
        !isObj(data) || data.status !== "sent" || typeof data.code !== "string" || !CODE_RE.test(data.code) ||
        typeof data.email !== "string" || !EMAIL_RE.test(data.email) || typeof data.expires_at !== "string"
      ) throw new Error("wolf_staff_code_issue fora do formato");
      const sent = await deps.sendMail(mailFor(data.email, data.code));
      if (!sent.ok) {
        deps.log({ msg: "mw-staff-verify: provedor", requestId, resultado: "failed", codigo: sent.code });
        // B42b: o código que não chegou é anulado na hora (não confirma); a anulação que falha fica só no log
        try {
          const voided = await deps.rpc("wolf_staff_code_void", { p_user_id: user });
          if (voided.error) deps.log({ msg: "mw-staff-verify: anular", requestId, ...errorInfo(voided.error) });
        } catch (err) {
          deps.log({ msg: "mw-staff-verify: anular", requestId, ...errorInfo(err) });
        }
        return json({ error: MSG.provider }, 502, cors);
      }
      deps.log({ msg: "mw-staff-verify: send", requestId, resultado: "sent" });
      return json({ verificado: false, enviado: true, vence_em: data.expires_at }, 200, cors);
    } catch (err) {
      deps.log({ msg: "mw-staff-verify: erro", requestId, acao: action, ...errorInfo(err) });
      return json({ error: MSG.internal }, 500, cors);
    }
  };
}
