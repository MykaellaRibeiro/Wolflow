// Descrição de cada mídia do "Lançamento com IA": de 1 a 200 caracteres (Manywolf docs/recados-front.md:579-580).
export const MAX_DESCRICAO = 200;
export const descricaoValida = (d: string) =>
  d.trim().length >= 1 && [...d.trim()].length <= MAX_DESCRICAO;
