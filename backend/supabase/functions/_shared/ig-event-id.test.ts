import { assertEquals, assertMatch } from "jsr:@std/assert@1";
import { extractIgEvents } from "./ig-event-id.ts";

const ACCOUNT = "17841401179873074";

function body(entry: Record<string, unknown>[]): unknown {
  return { object: "instagram", entry };
}

async function ids(payload: unknown): Promise<string[]> {
  return (await extractIgEvents(payload)).map((e) => e.event_id);
}

Deno.test("comentário em entry.changes[]", async () => {
  const b = body([{ id: ACCOUNT, time: 1, changes: [{ field: "comments", value: { id: "c1", text: "oi" } }] }]);
  assertEquals(await ids(b), [`comment:${ACCOUNT}:c1`]);
});

Deno.test("comentário no formato entry.field", async () => {
  const b = body([{ id: ACCOUNT, time: 1, field: "comments", value: { id: "c2", text: "oi" } }]);
  assertEquals(await ids(b), [`comment:${ACCOUNT}:c2`]);
});

Deno.test("live_comments", async () => {
  const b = body([{ id: ACCOUNT, time: 1, changes: [{ field: "live_comments", value: { id: "l1" } }] }]);
  assertEquals(await ids(b), [`live_comment:${ACCOUNT}:l1`]);
});

Deno.test("message, inclusive eco", async () => {
  const b = body([{
    id: ACCOUNT,
    time: 1,
    messaging: [
      { sender: { id: "u1" }, message: { mid: "m1", text: "oi" } },
      { sender: { id: ACCOUNT }, message: { mid: "m2", is_echo: true, metadata: "SENT_BY_AUTOMACOES" } },
    ],
  }]);
  assertEquals(await ids(b), [`message:${ACCOUNT}:m1`, `message:${ACCOUNT}:m2`]);
});

Deno.test("message com is_deleted", async () => {
  const b = body([{ id: ACCOUNT, time: 1, messaging: [{ sender: { id: "u1" }, message: { mid: "m3", is_deleted: true } }] }]);
  assertEquals(await ids(b), [`message_deleted:${ACCOUNT}:m3`]);
});

Deno.test("postback", async () => {
  const b = body([{ id: ACCOUNT, time: 1, messaging: [{ sender: { id: "u1" }, postback: { mid: "p1", payload: "X" } }] }]);
  assertEquals(await ids(b), [`postback:${ACCOUNT}:p1`]);
});

Deno.test("read com mid e com watermark", async () => {
  const b = body([{
    id: ACCOUNT,
    time: 1,
    messaging: [
      { sender: { id: "u1" }, read: { mid: "m4" } },
      { sender: { id: "u1" }, read: { watermark: 1700000000 } },
    ],
  }]);
  assertEquals(await ids(b), [`seen:${ACCOUNT}:u1:m4`, `seen:${ACCOUNT}:u1:1700000000`]);
});

Deno.test("reaction", async () => {
  const b = body([{
    id: ACCOUNT,
    time: 1,
    messaging: [{ sender: { id: "u1" }, timestamp: 1700000010, reaction: { mid: "m5", action: "react" } }],
  }]);
  assertEquals(await ids(b), [`reaction:${ACCOUNT}:u1:m5:react:1700000010`]);
});

Deno.test("react, unreact, react na mesma mensagem geram 3 ids distintos", async () => {
  const b = body([{
    id: ACCOUNT,
    time: 1,
    messaging: [
      { sender: { id: "u1" }, timestamp: 1700000020, reaction: { mid: "m6", action: "react" } },
      { sender: { id: "u1" }, timestamp: 1700000021, reaction: { mid: "m6", action: "unreact" } },
      { sender: { id: "u1" }, timestamp: 1700000022, reaction: { mid: "m6", action: "react" } },
    ],
  }]);
  const result = await ids(b);
  assertEquals(result.length, 3);
  assertEquals(new Set(result).size, 3);
});

Deno.test("mesmo evento de reação duas vezes gera o mesmo id", async () => {
  const event = { sender: { id: "u1" }, timestamp: 1700000030, reaction: { mid: "m7", action: "react" } };
  const [first] = await ids(body([{ id: ACCOUNT, time: 1, messaging: [event] }]));
  const [second] = await ids(body([{ id: ACCOUNT, time: 2, messaging: [structuredClone(event)] }]));
  assertEquals(first, second);
});

Deno.test("referral", async () => {
  const b = body([{ id: ACCOUNT, time: 1, messaging: [{ sender: { id: "u1" }, timestamp: 1700000001, referral: { ref: "x" } }] }]);
  assertEquals(await ids(b), [`referral:${ACCOUNT}:u1:1700000001`]);
});

Deno.test("qualquer outro vira unknown com sha256 do evento", async () => {
  const event = { field: "mentions", value: { media_id: "x" } };
  const expected = Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(event)))),
    (b) => b.toString(16).padStart(2, "0"),
  ).join("");
  const [id] = await ids(body([{ id: ACCOUNT, time: 1, changes: [event] }]));
  assertEquals(id, `unknown:${ACCOUNT}:${expected}`);
  assertMatch(id, /^unknown:\d+:[0-9a-f]{64}$/);
});

Deno.test("2 entry e 3 eventos geram 3 event_ids distintos", async () => {
  const b = body([
    { id: ACCOUNT, time: 1, changes: [{ field: "comments", value: { id: "c1" } }] },
    {
      id: ACCOUNT,
      time: 2,
      messaging: [
        { sender: { id: "u1" }, message: { mid: "m1" } },
        { sender: { id: "u1" }, reaction: { mid: "m1", action: "react" } },
      ],
    },
  ]);
  const result = await ids(b);
  assertEquals(result.length, 3);
  assertEquals(new Set(result).size, 3);
});

Deno.test("mesmo corpo duas vezes gera os mesmos ids", async () => {
  const raw = JSON.stringify(body([
    { id: ACCOUNT, time: 1, changes: [{ field: "comments", value: { id: "c1" } }, { field: "mentions", value: { x: 1 } }] },
  ]));
  assertEquals(await ids(JSON.parse(raw)), await ids(JSON.parse(raw)));
});

Deno.test("payload leva o evento isolado, entry.id e entry.time", async () => {
  const [event] = await extractIgEvents(body([{ id: ACCOUNT, time: 42, changes: [{ field: "comments", value: { id: "c1" } }] }]));
  assertEquals(event.payload, { entry_id: ACCOUNT, entry_time: 42, event: { field: "comments", value: { id: "c1" } } });
});

Deno.test("corpo sem entry não gera eventos", async () => {
  assertEquals(await ids({ object: "instagram" }), []);
  assertEquals(await ids(null), []);
});
