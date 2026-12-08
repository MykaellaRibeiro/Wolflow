// Os 3 canais do painel: ícone, cor (tokens --canal-* do styles.css) e a tela de cada um ("Ver tudo" e "Conecte").
import { Instagram, Mail, Users, type LucideIcon } from "lucide-react";

export type ChaveCanal = "instagram" | "whatsapp" | "email";
type Rota =
  "/flows" | "/groups/campaigns" | "/email/campaigns" | "/settings/channels" | "/settings/email";

export type MetaCanal = {
  titulo: string;
  icone: LucideIcon;
  /** Pastilha do ícone: fundo suave e ícone na cor do canal. */
  pastilha: string;
  /** Cor da série principal do gráfico (CSS). */
  cor: string;
  verTudo: Rota;
  conectar: { canal: string; para: Rota; rotulo: string };
};

export const CANAIS: Record<ChaveCanal, MetaCanal> = {
  instagram: {
    titulo: "Instagram",
    icone: Instagram,
    pastilha: "bg-canal-instagram-soft text-canal-instagram",
    cor: "var(--color-canal-instagram)",
    verTudo: "/flows",
    conectar: { canal: "Instagram", para: "/settings/channels", rotulo: "Ir para Canais" },
  },
  whatsapp: {
    titulo: "Grupos",
    icone: Users,
    pastilha: "bg-canal-whatsapp-soft text-canal-whatsapp",
    cor: "var(--color-canal-whatsapp)",
    verTudo: "/groups/campaigns",
    conectar: { canal: "WhatsApp", para: "/settings/channels", rotulo: "Ir para Canais" },
  },
  email: {
    titulo: "E-mail",
    icone: Mail,
    pastilha: "bg-canal-email-soft text-canal-email",
    cor: "var(--color-canal-email)",
    verTudo: "/email/campaigns",
    conectar: { canal: "e-mail", para: "/settings/email", rotulo: "Ir para E-mail" },
  },
};

/** Superfície dos cartões e blocos do painel: levemente translúcida sobre o fundo, borda fina, sombra suave, 16 px. */
export const SUPERFICIE =
  "rounded-card border border-border bg-card-vidro shadow-card backdrop-blur-sm";
