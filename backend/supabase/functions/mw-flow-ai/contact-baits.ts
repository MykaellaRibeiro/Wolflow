// Iscas sintéticas de contato (nenhum contato real), usadas pelos testes do detector da B18c-6 (contact.ts,
// wa-launch-guard.test.ts) e, as mesmas, pelo teste da redact_contact do banco (B22c,
// supabase/tests/b22c_public_report_redact.sql; scripts/b22c-redact-baits.test.ts confere que estão lá). Só de teste:
// nenhuma Edge importa este arquivo.
export const BAITS = [
  "isca.teste@exemplo.com",
  "(81) 99999-0000",
  "81 999990000",
  "+55 81 99999-0000",
  "5581999990000",
  "99999-0000",
  "(81) 3456-7890",
  "0800 123 4567",
  "+1 415 555 0100",
  "+44 20 7946 0958",
  "+351 912 345 678",
  "wa.me/5581999990000",
  "https://wa.me/5581999990000?text=oi",
  "api.whatsapp.com/send?phone=5581999990000",
  "chat.whatsapp.com/IscaConvite",
  "tel:+5581999990000",
  "mailto:isca.teste@exemplo.com",
];
// B22c: o jid, só no banco (a IA da B18c-6 nunca recebe jid)
export const JID_BAITS = ["5581999990000@s.whatsapp.net", "120363000000000000@g.us", "123456789012345@lid"];
// o que não é contato (preço, datas, horas, números grandes, @ do Instagram, CEP, anos)
export const NOT_CONTACT = [
  "R$ 1.997,00 em 12x de R$ 197,90",
  "Live dia 15/11 às 20:00",
  "2026-11-15T20:00",
  "+500 alunos",
  "+1.000.000 de visualizações",
  "+10.000.000 de visualizações",
  "Turma 2025-2026",
  "CEP 50000-000",
  "Siga @maria.bolos",
  "Bolo de R$ 10.000.000,00",
  "Chame no WhatsApp do grupo",
  "10 mil alunos e 97% de aprovação",
];
