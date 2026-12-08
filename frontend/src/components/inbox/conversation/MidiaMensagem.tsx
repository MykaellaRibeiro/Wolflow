// Anexo da mensagem na conversa (contrato: messages.media_type e attachments como a Meta mandou, { type, payload }).
// Regra de segurança (src/lib/links.ts): só vale payload.url https:// com host instagram.com, www.instagram.com,
// *.cdninstagram.com ou *.fbcdn.net; qualquer outro valor é ignorado e nada de attachments vira HTML. image e sticker com link válido
// aparecem como imagem (o link expira: se não carregar, vira o cartão); o resto é um cartão com o tipo e
// "Abrir no Instagram" (o link válido, senão o perfil do contato; sem username, o texto do contrato).
import { useState } from "react";
import {
  CircleDashed,
  ExternalLink,
  Image,
  type LucideIcon,
  Mic,
  MousePointerClick,
  Paperclip,
  Repeat2,
  Smile,
  Video,
} from "lucide-react";

import { BotaoSecundario } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { linkMidiaInstagram } from "@/lib/links";

const MIDIA: Record<string, { rotulo: string; icone: LucideIcon }> = {
  image: { rotulo: "Foto", icone: Image },
  sticker: { rotulo: "Figurinha", icone: Smile },
  video: { rotulo: "Vídeo", icone: Video },
  audio: { rotulo: "Áudio", icone: Mic },
  share: { rotulo: "Publicação compartilhada", icone: Repeat2 },
  story_mention: { rotulo: "Mencionou você no story", icone: CircleDashed },
  template: { rotulo: "Mensagem com botão", icone: MousePointerClick },
  unknown: { rotulo: "Anexo", icone: Paperclip },
};
const SEM_LINK = "Abra o app do Instagram para ver esta mensagem.";
// Mídia enviada por nós: o story_mention não é uma menção a nós.
const ROTULO_ENVIADA: Record<string, string> = { story_mention: "Menção no story" };

/** Primeiro payload.url válido entre os anexos (lista ou um anexo só). */
function linkDosAnexos(attachments: unknown): string | null {
  const lista = Array.isArray(attachments) ? attachments : attachments ? [attachments] : [];
  for (const a of lista) {
    if (!a || typeof a !== "object") continue;
    const payload = (a as Record<string, unknown>)["payload"];
    if (!payload || typeof payload !== "object") continue;
    const link = linkMidiaInstagram((payload as Record<string, unknown>)["url"]);
    if (link) return link;
  }
  return null;
}

/** Perfil do contato no Instagram; só com username no formato do Instagram. */
function perfil(username: string | null): string | null {
  const u = username?.replace(/^@/, "") ?? "";
  return /^[A-Za-z0-9._]{1,30}$/.test(u) ? `https://instagram.com/${u}` : null;
}

export function MidiaMensagem({
  mediaType,
  attachments,
  username,
  enviada = false,
}: {
  mediaType: string;
  attachments: unknown;
  username: string | null;
  enviada?: boolean;
}) {
  const base = MIDIA[mediaType] ?? MIDIA["unknown"]!;
  const rotuloEnviada = enviada ? ROTULO_ENVIADA[mediaType] : undefined;
  const tipo = rotuloEnviada ? { ...base, rotulo: rotuloEnviada } : base;
  const link = linkDosAnexos(attachments);
  const [quebrou, setQuebrou] = useState(false);

  if (link && (mediaType === "image" || mediaType === "sticker") && !quebrou) {
    return (
      <img
        src={link}
        alt={tipo.rotulo}
        loading="lazy"
        referrerPolicy="no-referrer"
        onError={() => setQuebrou(true)}
        className={cn(
          "block h-auto max-h-[320px] max-w-full rounded-[10px] object-contain",
          mediaType === "sticker" ? "w-[140px]" : "w-[min(280px,100%)]",
        )}
      />
    );
  }

  const destino = link ?? perfil(username);
  return (
    <span className="flex min-w-0 flex-col gap-2.5">
      <span className="flex items-center gap-2 font-medium">
        <tipo.icone className="size-4 shrink-0" strokeWidth={1.6} aria-hidden />
        {tipo.rotulo}
      </span>
      {destino ? (
        <BotaoSecundario
          asChild
          className="h-9 self-start rounded-[6px] px-3 text-[13px] text-foreground"
        >
          <a
            href={destino}
            target="_blank"
            rel="noopener noreferrer"
            // O leitor de tela ouve o tipo, o destino e a nova aba; o texto visível fica dentro do nome.
            aria-label={`${tipo.rotulo}: Abrir no Instagram, ${link ? "o anexo" : "o perfil do contato"}, abre em nova aba`}
          >
            Abrir no Instagram
            <ExternalLink className="size-3.5" strokeWidth={1.8} aria-hidden />
          </a>
        </BotaoSecundario>
      ) : (
        <span className="text-[13px] opacity-90">{SEM_LINK}</span>
      )}
    </span>
  );
}
