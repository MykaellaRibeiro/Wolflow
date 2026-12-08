// Página pública /termos: Termos de Uso do WolFlow. Sem login, sempre no tema claro (PaginaLegal).
import { PaginaLegal } from "@/components/publico/PaginaLegal";

const CONTROLADOR =
  "A M R GOMES MARKETING DIGITAL E PERFORMACE LTDA, CNPJ 41.232.977/0001-11, São Luís/MA";

export function Termos() {
  return (
    <PaginaLegal
      titulo="Termos de Uso do WolFlow"
      resumoEn="WolFlow Terms of Use. WolFlow is a service for companies. The client company is responsible for the content it sends and must use the service in accordance with Meta's policies. We may suspend access in case of abuse. Contact: contato@wolfgestao.com."
    >
      <p>
        Estes termos regem o uso do WolFlow, serviço operado por {CONTROLADOR}, contato{" "}
        <a href="mailto:contato@wolfgestao.com">contato@wolfgestao.com</a>.
      </p>

      <h2>Serviço para empresas</h2>
      <p>
        O WolFlow é um serviço para empresas automatizarem respostas e organizarem a caixa de
        entrada das suas contas profissionais do Instagram.
      </p>

      <h2>Responsabilidade pelo conteúdo</h2>
      <p>
        A empresa cliente é responsável pelo conteúdo que envia por meio do WolFlow, incluindo
        respostas automáticas, mensagens e disparos.
      </p>

      <h2>Uso de acordo com as políticas da Meta</h2>
      <p>
        O uso do WolFlow deve seguir as políticas da Meta e do Instagram. A empresa cliente se
        compromete a não usar o serviço para spam, golpes ou qualquer prática proibida por essas
        políticas.
      </p>

      <h2>Suspensão em caso de abuso</h2>
      <p>
        Em caso de abuso ou de descumprimento destes termos, podemos suspender o acesso da empresa
        ao serviço.
      </p>

      <h2>Contato</h2>
      <p>
        Dúvidas sobre estes termos:{" "}
        <a href="mailto:contato@wolfgestao.com">contato@wolfgestao.com</a>.
      </p>
    </PaginaLegal>
  );
}
