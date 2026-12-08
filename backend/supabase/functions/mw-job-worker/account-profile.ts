// Foto da conta renovada (B3.17), chamada pelo ig_media_sync com o token já lido: o link do CDN da Meta expira em
// poucos dias. claim_ig_account_profile_refresh reserva antes da chamada (sem sucesso no dia UTC e última tentativa há
// mais de 1 h); depois um GET /me?fields=profile_picture_url, sem retry HTTP. Link https da Meta vai para
// save_ig_account_picture; qualquer falha mantém o link antigo e a próxima tentativa vem em 1 h. 190 segue a regra da
// renovação (fail_ig_token_refresh com a emissão lida). Nunca derruba o job: o resultado do job é o dos posts.
// Nunca loga o link nem o token; token só no header Authorization.
import { classifyMetaError } from "../_shared/ig-send.ts";
import type { EngineDeps } from "./engine.ts";
import { errorMessage } from "./worker.ts";

const GRAPH_URL = "https://graph.instagram.com";
const MAX_URL = 2048;
// a mesma regex do save_ig_account_picture (B3.17b; o ~* vira a flag i): cada rótulo do host com 1 a 63 caracteres de
// [a-z0-9-] sem hífen na ponta, domínio da Meta, depois / ou ? ou fim, e nenhum # em lugar nenhum
const PICTURE_URL = /^https:\/\/([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+(cdninstagram\.com|fbcdn\.net)([/?][^#]*)?$/i;
const LABEL = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;
const META_HOSTS = [".cdninstagram.com", ".fbcdn.net"];

export type AccountProfileDeps = Pick<EngineDeps, "rpc" | "fetch">;
type Log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) => void;

export async function refreshAccountPicture(
  igAccountId: string,
  workspaceId: string | null,
  token: string,
  issuedAt: string,
  version: string,
  signal: AbortSignal,
  deps: AccountProfileDeps,
  log: Log,
): Promise<void> {
  const skip = (motivo: string) =>
    log("warn", { msg: "mw-job-worker: foto da conta não renovada", ig_account_id: igAccountId, motivo });
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await deps.rpc(fn, args, signal);
    if (error) throw error;
    return data;
  };

  try {
    const claimed = await call("claim_ig_account_profile_refresh", {
      p_ig_account_id: igAccountId,
      p_workspace_id: workspaceId,
      p_expected_issued_at: issuedAt,
    });
    // false: já renovada hoje, tentativa há menos de 1 h, conta fora de connected ou token trocado
    if (claimed !== true) return;

    let res: Response;
    try {
      res = await deps.fetch(`${GRAPH_URL}/${version}/me?fields=profile_picture_url`, {
        headers: { Authorization: `Bearer ${token}` },
        signal,
      });
    } catch (err) {
      // só o nome do erro: a mensagem do erro de rede traz a URL
      return skip(`falha de rede: ${err instanceof Error ? err.name : "Error"}`);
    }
    let body: unknown = null;
    try {
      body = await res.json();
    } catch {
      body = null;
    }
    if (!res.ok) {
      // só status e código: a mensagem da Meta não vai para log
      const error = classifyMetaError(res.status, body);
      if (error.code === 190) {
        const status = await call("fail_ig_token_refresh", {
          p_ig_account_id: igAccountId,
          p_workspace_id: workspaceId,
          p_invalid_token: true,
          p_expected_issued_at: issuedAt,
        });
        return skip(`token inválido (190), conta ${String(status)}`);
      }
      return skip(`a Meta recusou a leitura do perfil (HTTP ${res.status}, código ${error.code ?? "nenhum"})`);
    }

    const url = (body as { profile_picture_url?: unknown } | null)?.profile_picture_url;
    if (typeof url !== "string" || url === "") return skip("sem_foto");
    if (!isValidPictureUrl(url)) return skip("url_invalida");

    const saved = await call("save_ig_account_picture", {
      p_ig_account_id: igAccountId,
      p_workspace_id: workspaceId,
      p_url: url,
      p_expected_issued_at: issuedAt,
    });
    // false: reconexão ou saída de connected no meio; resultado obsoleto e nada mudou
    log("log", { msg: "mw-job-worker: foto da conta", ig_account_id: igAccountId, foto_renovada: saved === true });
  } catch (err) {
    log("error", { msg: "mw-job-worker: foto da conta erro de banco", ig_account_id: igAccountId, erro: errorMessage(err) });
  }
}

// Mesma regra do save_ig_account_picture (a regex é a do SQL), mais a leitura pelo new URL(): só https, sem porta,
// usuário nem senha, sem # em nenhum lugar, cada rótulo do host com 1 a 63 de [a-z0-9-] sem hífen na ponta, host da
// Meta, até 2048 caracteres contados como no char_length. Nunca aceita o que o SQL recusaria (a regex é a mesma).
export function isValidPictureUrl(url: string): boolean {
  if ([...url].length > MAX_URL || url.includes("#") || !PICTURE_URL.test(url)) return false;
  let u: URL;
  try {
    u = new URL(url);
  } catch {
    return false;
  }
  return u.protocol === "https:" && u.port === "" && u.username === "" && u.password === "" && u.hash === "" &&
    META_HOSTS.some((h) => u.hostname.endsWith(h)) && u.hostname.split(".").every((l) => LABEL.test(l));
}
