// Termo do "Buscar grupo" (Grupos, Grupos automáticos, escolha de grupos e Link para o cliente) e a forma de comparar
// nomes no navegador.
import { useState } from "react";

import { useDebounced } from "@/hooks/useInbox";
import { semAcento } from "@/lib/api";

export const ID_BUSCA_GRUPO = "busca-grupo";

/** Sem acento e em minúscula. */
export const comparavel = (s: string) => semAcento(s.normalize("NFC")).toLocaleLowerCase("pt-BR");

// busca = o termo depois de 250 ms parado; apagar vale na hora. Limpar devolve o foco ao campo (o botão some).
export function useBuscaGrupo(id = ID_BUSCA_GRUPO) {
  const [termo, setTermo] = useState("");
  const atrasada = useDebounced(termo.trim(), 250);
  const busca = termo.trim() === "" ? "" : atrasada;
  const limpar = () => {
    setTermo("");
    document.getElementById(id)?.focus();
  };
  return { termo, setTermo, busca, limpar };
}
