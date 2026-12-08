import { clsx, type ClassValue } from "clsx";
import { extendTailwindMerge } from "tailwind-merge";

// O cn de src/lib/utils não conhece os tokens do docs/design: tomaria text-label por cor e o
// apagaria ao lado de text-flame, e não juntaria rounded-card com rounded-panel.
const twMerge = extendTailwindMerge({
  extend: {
    theme: {
      text: ["label", "meta"],
      radius: ["chip", "card", "panel"],
      shadow: ["card", "card-hover", "modal", "glow", "glow-strong"],
    },
  },
});

export function cn(...inputs: ClassValue[]) {
  return twMerge(clsx(inputs));
}
