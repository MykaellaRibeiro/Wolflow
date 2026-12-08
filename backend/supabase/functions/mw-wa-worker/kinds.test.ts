// Os kinds do mw-wa-worker não se cruzam com os do mw-job-worker nem com o do mw-email-worker: os três usam a mesma fila
// (claim_jobs por lista de kinds). Os outros workers são lidos como texto, sem importar nada deles.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { KINDS } from "./worker.ts";

const dir = new URL("..", import.meta.url);

Deno.test("kinds disjuntos entre mw-wa-worker, mw-job-worker e mw-email-worker", async () => {
  const handlers = await Deno.readTextFile(new URL("mw-job-worker/handlers.ts", dir));
  const body = handlers.slice(handlers.indexOf("export function createHandlers"));
  const block = body.slice(0, body.indexOf("\n  };"));
  const jobKinds = [...block.matchAll(/^\s{4}([a-z_]+): \(/gm)].map((m) => m[1]);
  // a leitura achou o mapa (senão o teste passaria vazio)
  assert(jobKinds.includes("wa_process_event") && jobKinds.includes("process_event"), jobKinds.join(", "));

  const email = await Deno.readTextFile(new URL("mw-email-worker/worker.ts", dir));
  const emailKinds = [...email.matchAll(/export const KIND = "([a-z_]+)"/g)].map((m) => m[1]);
  assertEquals(emailKinds, ["email_domain_check"]);

  assertEquals(KINDS.filter((k) => jobKinds.includes(k) || emailKinds.includes(k)), []);
  assertEquals(new Set(KINDS).size, KINDS.length);
});
