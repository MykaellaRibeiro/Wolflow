// Aba Visual: GrapesJS com o preset MJML, carregado só aqui (import dinâmico) para não pesar o resto do app. O editor
// abre a partir do MJML salvo e devolve o MJML pelo getHtml do preset.
import { forwardRef, useEffect, useImperativeHandle, useRef, useState } from "react";
import type { Editor } from "grapesjs";

import { Esqueleto, MensagemErro } from "@/components/wolflow/base";

export type EditorVisualApi = {
  getMjml: () => string;
  setMjml: (mjml: string) => void;
  setDevice: (device: "Desktop" | "Mobile portrait") => void;
};

const padrao = (m: unknown) =>
  m && typeof m === "object" && "default" in m ? (m as { default: unknown }).default : m;

export const MJML_VAZIO = "<mjml><mj-body></mj-body></mjml>";
const FALHOU = "Não foi possível abrir o editor. Recarregue a página.";

export const EditorVisual = forwardRef<EditorVisualApi, { inicial: string; onMudou: () => void }>(
  function EditorVisual({ inicial, onMudou }, ref) {
    const container = useRef<HTMLDivElement>(null);
    const editor = useRef<Editor | null>(null);
    const mudou = useRef(onMudou);
    mudou.current = onMudou;
    const [pronto, setPronto] = useState(false);
    const [erro, setErro] = useState(false);
    // Antes de o editor existir, o último MJML recebido fica guardado: é com ele que o editor abre.
    const guardado = useRef(inicial);

    useImperativeHandle(ref, () => ({
      getMjml: () => (editor.current ? editor.current.getHtml() : guardado.current),
      setMjml: (mjml) => {
        if (editor.current) editor.current.setComponents(mjml || MJML_VAZIO);
        else guardado.current = mjml;
      },
      setDevice: (device) => editor.current?.setDevice(device),
    }));

    useEffect(() => {
      let vivo = true;
      void (async () => {
        try {
          // Textos do editor em português (locale pt do GrapesJS e do preset MJML).
          const [
            { default: grapesjs },
            { default: mjml },
            { default: ptCore },
            { default: ptMjml },
          ] = await Promise.all([
            import("grapesjs"),
            import("grapesjs-mjml"),
            import("grapesjs/locale/pt.mjs"),
            import("grapesjs-mjml/locale/pt.js"),
            import("grapesjs/dist/css/grapes.min.css"),
          ]);
          if (!vivo || !container.current) return;
          // grapesjs-mjml e o locale dele são CommonJS: conforme o empacotamento, o export vem dentro de default.
          const pluginMjml = padrao(mjml) as (e: Editor, opts: Record<string, unknown>) => void;
          const e = grapesjs.init({
            container: container.current,
            height: "100%",
            fromElement: false,
            storageManager: false,
            i18n: { locale: "pt", detectLocale: false, messages: { pt: ptCore } },
            plugins: [(e: Editor) => pluginMjml(e, { i18n: { pt: padrao(ptMjml) } })],
            components: guardado.current || MJML_VAZIO,
          });
          editor.current = e;
          e.on("load", () => {
            if (!vivo) return;
            setPronto(true);
            // Mudança depois de carregar: o template fica com mudança não salva.
            e.on("update", () => mudou.current());
          });
        } catch {
          if (vivo) setErro(true);
        }
      })();
      return () => {
        vivo = false;
        editor.current?.destroy();
        editor.current = null;
      };
      // O editor abre uma vez com o MJML inicial; trocas depois passam pelo setMjml.
      // eslint-disable-next-line react-hooks/exhaustive-deps
    }, []);

    return (
      <div className="relative h-full min-h-[560px] overflow-hidden rounded-lg border bg-card">
        {erro && (
          <div className="p-4">
            <MensagemErro alerta>{FALHOU}</MensagemErro>
          </div>
        )}
        {!pronto && !erro && (
          <div
            className="absolute inset-0 p-4"
            role="status"
            aria-busy="true"
            aria-label="Abrindo o editor"
          >
            <Esqueleto className="h-full rounded-lg" />
          </div>
        )}
        <div ref={container} className="h-full" />
      </div>
    );
  },
);
