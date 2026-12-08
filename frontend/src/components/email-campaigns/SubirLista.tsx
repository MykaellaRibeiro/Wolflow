// "Subir lista (CSV)" da campanha nova de e-mail (B28, email-4): a importação de contatos de hoje (ImportarContatos)
// numa janela, com a tag fixa da lista, a origem "importação CSV" e a caixa do consentimento. "Usar na campanha"
// fecha a janela e devolve a tag para a audiência. Fechar no meio da gravação pede confirmação (o aviso de hoje).
import { useState } from "react";
import { Upload } from "lucide-react";

import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { BotaoSecundario } from "@/components/wolflow/base";
import { ImportarContatos } from "@/components/contacts/ImportarContatos";
import { commitEmCurso, importacaoGuardada } from "@/components/contacts/commitImportacao";
import {
  CONSENTIMENTO_LISTA,
  ORIGEM_LISTA,
  tagDaLista,
} from "@/components/email-campaigns/listaCsv";

const FECHAR = "A importação continua no servidor. Fechar mesmo assim?";
// O cartão da importação é o painel; o X do Dialog sairia por cima do "Voltar para a campanha" (Esc também fecha).
const JANELA =
  "max-h-[calc(100dvh-32px)] max-w-[960px] overflow-y-auto border-0 bg-transparent p-0 shadow-none [&>button:last-child]:hidden";

export function SubirLista({
  workspaceId,
  nomeCampanha,
  timeZone,
  onUsar,
}: {
  workspaceId: string;
  nomeCampanha: string;
  timeZone: string;
  onUsar: (tag: string) => void;
}) {
  const [aberto, setAberto] = useState(false);
  const [tag, setTag] = useState("");

  function abrir() {
    // Importação em curso ou com o relatório aberto: a janela volta nela, com a tag de quando começou.
    if (!tag || !importacaoGuardada(workspaceId)) setTag(tagDaLista(nomeCampanha, timeZone));
    setAberto(true);
  }
  function fechar() {
    const emCurso = commitEmCurso(importacaoGuardada(workspaceId)?.previa.import_id);
    if (emCurso && !window.confirm(FECHAR)) return;
    setAberto(false);
  }

  return (
    <>
      <BotaoSecundario type="button" className="h-9 gap-2 px-3 text-[13px]" onClick={abrir}>
        <Upload className="size-4" strokeWidth={1.6} aria-hidden />
        Subir lista (CSV)
      </BotaoSecundario>
      <Dialog open={aberto} onOpenChange={(v) => (v ? abrir() : fechar())}>
        <DialogContent className={JANELA} aria-describedby={undefined}>
          <DialogTitle className="sr-only">Subir lista (CSV)</DialogTitle>
          {tag && (
            <ImportarContatos
              key={workspaceId}
              workspaceId={workspaceId}
              tagFixa={tag}
              origemFixa={ORIGEM_LISTA}
              rotuloConsentimento={CONSENTIMENTO_LISTA}
              rotuloVoltar="Voltar para a campanha"
              rotuloConcluir="Usar na campanha"
              onVoltar={() => setAberto(false)}
              onVerContatos={() => {
                setAberto(false);
                onUsar(tag);
              }}
            />
          )}
        </DialogContent>
      </Dialog>
    </>
  );
}
