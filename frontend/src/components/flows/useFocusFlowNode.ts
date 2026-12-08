// Leva a um bloco do canvas: seleciona (o painel dele abre pelo onSelectionChange do canvas) e centraliza.
// Usado pela lista "Corrija antes de publicar" (FlowHeader.tsx) e pelos avisos do publicar (FlowBuilder.tsx);
// quem chama fecha a própria lista.
import { useCallback } from "react";
import { useReactFlow, useStoreApi, type Edge } from "@xyflow/react";

import type { BuilderNode } from "./flowGraph";
import { nodeWidth } from "./nodeLook";

export function useFocusFlowNode() {
  const { getInternalNode, getZoom, setCenter } = useReactFlow<BuilderNode, Edge>();
  const store = useStoreApi<BuilderNode, Edge>();

  return useCallback(
    (id: string) => {
      const node = getInternalNode(id);
      if (!node) return;
      store.getState().addSelectedNodes([id]);
      const { x, y } = node.internals.positionAbsolute;
      const w = node.measured.width ?? nodeWidth(node.type!);
      const h = node.measured.height ?? 100;
      // No desktop o painel estreita o canvas: espera a nova largura (ou ~8 quadros, se ela não muda).
      const largura = store.getState().width;
      let quadros = 0;
      const centrar = () => {
        if (store.getState().width === largura && ++quadros < 8) {
          requestAnimationFrame(centrar);
          return;
        }
        void setCenter(x + w / 2, y + h / 2, { zoom: getZoom(), duration: 250 });
      };
      requestAnimationFrame(centrar);
    },
    [getInternalNode, getZoom, setCenter, store],
  );
}
