// Textos da edição sem código (B26a; Manywolf docs/lovable-prompts/email-2.md:39-43 e :53-56).
import type { AvisoEditavel, TemplateEditavel } from "@/lib/api";

export const TEXTO_MAX = 5000;
export const LINK_MAX = 2048;
export const ERRO_LINK = "O link precisa começar com https:// e ter até 2.048 caracteres.";
export const ERRO_TEXTO = "O texto pode ter até 5.000 caracteres.";
export const NOTA_TEXTO =
  "O texto fica com o estilo do bloco; negrito ou cor de um trecho se perdem ao salvar.";

/** Link aceito pela Edge: começa com https://, sem espaço, até 2.048 caracteres. */
export const linkValido = (v: string) => v.length <= LINK_MAX && /^https:\/\/\S+$/.test(v);

export function textoDoAviso(a: AvisoEditavel): string {
  switch (a.type) {
    case "link_truncated":
      return `Link incompleto (tem "..."): ${a.link}`;
    case "image_truncated":
      return 'Imagem com endereço incompleto (tem "..."): ela não carrega.';
    case "image_not_ours":
      return "Imagem fora do WolFlow: pode não carregar. Salve o modelo de novo para trazer a imagem.";
    case "button_no_link":
      return `Botão sem link: ${a.rotulo}`;
  }
}

export const nomeDoTipo = (t: TemplateEditavel["tipo"]) =>
  t === "texto" ? "Texto" : t === "botao" ? "Botão" : "Imagem";

/** O texto resumido da lista: até 60 caracteres. */
export const resumo = (v: string) => (v.length > 60 ? `${v.slice(0, 57).trimEnd()}…` : v);
