// Deriva um event_id estável para cada evento do webhook do Instagram (unique provider + event_id).
// Regra: docs/instagram-integracao.md › Webhook, itens 4 e 5, e a lista de event_id.

type JsonObject = Record<string, unknown>;

export type IgEventPayload = { entry_id: string; entry_time: number | null; event: JsonObject };
export type IgWebhookEvent = { event_id: string; payload: IgEventPayload };

// Um POST traz vários entry, e cada entry vários eventos: devolve um item por evento.
export async function extractIgEvents(body: unknown): Promise<IgWebhookEvent[]> {
  if (!isObject(body) || !Array.isArray(body.entry)) return [];

  const events: IgWebhookEvent[] = [];
  for (const entry of body.entry) {
    if (!isObject(entry)) continue;
    const entryId = idString(entry.id) ?? "";
    const entryTime = typeof entry.time === "number" ? entry.time : null;

    // Comentário chega em entry.changes[] ou direto em entry.field/entry.value.
    const changes = Array.isArray(entry.changes) ? entry.changes.filter(isObject) : [];
    if (typeof entry.field === "string") changes.push({ field: entry.field, value: entry.value });
    for (const change of changes) {
      events.push(await toEvent(entryId, entryTime, change, changeEventId(entryId, change)));
    }

    const messaging = Array.isArray(entry.messaging) ? entry.messaging.filter(isObject) : [];
    for (const item of messaging) {
      events.push(await toEvent(entryId, entryTime, item, messagingEventId(entryId, item)));
    }
  }
  return events;
}

function changeEventId(entryId: string, change: JsonObject): string | null {
  const valueId = isObject(change.value) ? idString(change.value.id) : null;
  if (!valueId) return null;
  if (change.field === "comments") return `comment:${entryId}:${valueId}`;
  if (change.field === "live_comments") return `live_comment:${entryId}:${valueId}`;
  return null;
}

function messagingEventId(entryId: string, item: JsonObject): string | null {
  const senderId = isObject(item.sender) ? idString(item.sender.id) : null;

  if (isObject(item.message)) {
    const mid = idString(item.message.mid);
    if (!mid) return null;
    return item.message.is_deleted === true ? `message_deleted:${entryId}:${mid}` : `message:${entryId}:${mid}`;
  }
  if (isObject(item.postback)) {
    const mid = idString(item.postback.mid);
    return mid ? `postback:${entryId}:${mid}` : null;
  }
  if (isObject(item.read)) {
    const ref = idString(item.read.mid) ?? idString(item.read.watermark);
    return senderId && ref ? `seen:${entryId}:${senderId}:${ref}` : null;
  }
  if (isObject(item.reaction)) {
    // react → unreact → react na mesma mensagem: só o timestamp diferencia; retransmissão mantém o mesmo.
    const mid = idString(item.reaction.mid);
    const action = idString(item.reaction.action);
    const timestamp = idString(item.timestamp);
    return senderId && mid && action && timestamp
      ? `reaction:${entryId}:${senderId}:${mid}:${action}:${timestamp}`
      : null;
  }
  if (isObject(item.referral)) {
    const timestamp = idString(item.timestamp);
    return senderId && timestamp ? `referral:${entryId}:${senderId}:${timestamp}` : null;
  }
  return null;
}

async function toEvent(
  entryId: string,
  entryTime: number | null,
  event: JsonObject,
  derivedId: string | null,
): Promise<IgWebhookEvent> {
  const eventId = derivedId ?? `unknown:${entryId}:${await sha256Hex(JSON.stringify(event))}`;
  return { event_id: eventId, payload: { entry_id: entryId, entry_time: entryTime, event } };
}

async function sha256Hex(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  return Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
}

function idString(value: unknown): string | null {
  if (typeof value === "string" && value !== "") return value;
  if (typeof value === "number") return String(value);
  return null;
}

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
