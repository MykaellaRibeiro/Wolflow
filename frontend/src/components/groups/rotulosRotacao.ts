// Textos dos grupos automáticos (B19a, B19b, B19d; Manywolf docs/lovable-prompts/whatsapp-3.md, PASSOS 2 a 4).

type Tom = "sucesso" | "neutro" | "aviso" | "erro" | "flame";

/** Status do grupo automático (wa_rotations.status). */
export function statusRotacao(status: string): { rotulo: string; tom: Tom } {
  switch (status) {
    case "active":
      return { rotulo: "Ativo", tom: "sucesso" };
    case "paused":
      return { rotulo: "Pausado", tom: "neutro" };
    case "paused_account":
      return { rotulo: "Número desconectado", tom: "erro" };
    case "full":
      return { rotulo: "Cheio", tom: "aviso" };
    default:
      return { rotulo: status, tom: "neutro" };
  }
}

/** Frase do detalhe para os status que param a criação (whatsapp-3.md:63-66). */
export const TEXTO_STATUS: Record<string, string> = {
  paused: "Pausado: o link continua no grupo da vez e nenhum grupo novo é criado.",
  paused_account: "O número está desconectado: nenhum grupo novo é criado até reconectar.",
  full: "Cheio: quem abre o link vê que o grupo está cheio até o próximo ficar pronto.",
};

/** Estado de cada grupo da fila (whatsapp-3.md:62). */
export function estadoGrupo(estado: string): { rotulo: string; tom: Tom } {
  switch (estado) {
    case "creating":
      return { rotulo: "Criando", tom: "neutro" };
    case "unknown":
      return { rotulo: "Conferindo", tom: "neutro" };
    case "failed":
      return { rotulo: "Falhou", tom: "erro" };
    case "ready":
      return { rotulo: "Pronto", tom: "sucesso" };
    case "current":
      return { rotulo: "Grupo da vez", tom: "flame" };
    case "full":
      return { rotulo: "Cheio", tom: "aviso" };
    case "broken":
      return { rotulo: "Com problema", tom: "erro" };
    default:
      return { rotulo: estado, tom: "neutro" };
  }
}

export const CRIACAO: Record<string, string> = {
  desligada: "Criação: desligada",
  teste: "Criação: teste",
  ligada: "Criação: ligada",
};

export const SEM_APOIO =
  "Um grupo automático não cria grupos novos: falta um 2º número conectado (número de apoio). Escolha um número de apoio conectado.";

// Limites e textos do formulário: os mesmos da wa_rotation_save (Manywolf 20270145120000_mw_b19e_group_create_now.sql
// :189-234), para a validação no campo dizer o que o banco diria.
export const NOME_MAX = 90;
export const DESCRICAO_MAX = 2048;
export const LIMITE = { min: 50, max: 1024, padrao: 1000 };
export const PRECRIACAO = { min: 50, max: 95, padrao: 80 };
export const POR_DIA = { min: 1, max: 5, padrao: 3 };
export const ERRO_NOME = "O nome tem de 1 a 90 caracteres.";
export const ERRO_DESCRICAO = "A descrição tem até 2048 caracteres.";
export const ERRO_LIMITE = "O limite vai de 50 a 1.024 pessoas.";
export const ERRO_PRECRIACAO = "O próximo grupo é criado entre 50% e 95% do limite.";
export const ERRO_POR_DIA = "Escolha de 1 a 5 grupos novos por dia.";
export const ERRO_APOIO_CONTA =
  "Escolha um 2º número conectado para entrar nos grupos novos como admin.";
export const ERRO_APOIO_TELEFONE =
  "Digite o telefone de apoio com +55, DDD e número, por exemplo +55 11 91234-5678.";

/** Telefone do apoio sem espaço, parêntese, ponto e hífen; válido com +55, DDD e número (10 ou 11 dígitos). */
export const limparTelefone = (v: string) => v.replace(/[\s().-]/g, "");
export const telefoneValido = (v: string) => /^\+55\d{10,11}$/.test(limparTelefone(v));
