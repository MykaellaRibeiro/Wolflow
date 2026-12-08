// Página pública /privacidade: Política de Privacidade do WolFlow. Sem login, sempre no tema claro.
import { Link } from "@tanstack/react-router";

import { PaginaLegal } from "@/components/publico/PaginaLegal";

const CONTROLADOR =
  "A M R GOMES MARKETING DIGITAL E PERFORMACE LTDA, CNPJ 41.232.977/0001-11, São Luís/MA";

export function Privacidade() {
  return (
    <PaginaLegal
      titulo="Política de Privacidade do WolFlow"
      resumoEn="WolFlow Privacy Policy. We receive from Meta the username, profile photo and ID of the connected professional Instagram account, the comments and messages sent to that account, and an access token. We use this data only to power reply automation and the client company's inbox. Data is stored on Supabase servers in Brazil. We never sell or share data with third parties for advertising. We keep the data while the account is connected and delete it within 30 days after disconnection or a deletion request. To ask for deletion, see the data deletion page."
    >
      <p>
        Esta política explica quais dados o WolFlow recebe, para que eles são usados, onde ficam
        guardados e por quanto tempo. O controlador dos dados é {CONTROLADOR}, contato{" "}
        <a href="mailto:contato@wolfgestao.com">contato@wolfgestao.com</a>.
      </p>

      <h2>Quais dados recebemos da Meta</h2>
      <p>Quando uma empresa conecta sua conta profissional do Instagram ao WolFlow, recebemos:</p>
      <ul>
        <li>nome de usuário, foto e ID da conta profissional do Instagram conectada;</li>
        <li>comentários e mensagens enviados a essa conta;</li>
        <li>token de acesso, usado para que o WolFlow responda em nome da conta.</li>
      </ul>

      <h2>Para que usamos esses dados</h2>
      <p>
        Usamos os dados apenas para a automação de respostas e para a caixa de entrada da empresa
        cliente dentro do WolFlow. Nada mais.
      </p>

      <h2>Onde os dados ficam</h2>
      <p>Os dados ficam no Supabase, com servidores no Brasil.</p>

      <h2>Com quem compartilhamos</h2>
      <p>Não vendemos nem compartilhamos os dados com terceiros para publicidade.</p>

      <h2>Por quanto tempo guardamos</h2>
      <p>
        Guardamos os dados enquanto a conta estiver conectada. Depois da desconexão ou de um pedido
        de exclusão, apagamos os dados em até 30 dias.
      </p>

      <h2>Como pedir a exclusão dos seus dados</h2>
      <p>
        Veja o passo a passo na página de <Link to="/exclusao-de-dados">exclusão de dados</Link> ou
        escreva para <a href="mailto:contato@wolfgestao.com">contato@wolfgestao.com</a>.
      </p>
    </PaginaLegal>
  );
}
