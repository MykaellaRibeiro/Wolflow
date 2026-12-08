// Página pública /exclusao-de-dados: instruções para pedir a exclusão de dados do WolFlow.
// Sem login, sempre no tema claro.
import { PaginaLegal } from "@/components/publico/PaginaLegal";

export function ExclusaoDados() {
  return (
    <PaginaLegal
      titulo="Exclusão de dados"
      resumoEn="Data deletion instructions. To ask WolFlow to delete your data, send an e-mail to contato@wolfgestao.com with your Instagram @username. We delete the data within 30 days. A company can also disconnect its account in Settings > Channels, and any user can remove the app in Instagram > Settings > Apps and websites."
    >
      <p>
        Você pode pedir a exclusão dos seus dados do WolFlow a qualquer momento. Apagamos os dados
        em até 30 dias depois do pedido.
      </p>

      <h2>Pedir por e-mail</h2>
      <p>
        Escreva para <a href="mailto:contato@wolfgestao.com">contato@wolfgestao.com</a> informando o
        @ do seu Instagram. Apagamos os seus dados em até 30 dias.
      </p>

      <h2>Desconectar a conta (empresas)</h2>
      <p>
        Se você é a empresa que usa o WolFlow, pode desconectar a conta do Instagram em{" "}
        <strong>Configurações &gt; Canais</strong>. Depois da desconexão, apagamos os dados em até
        30 dias.
      </p>

      <h2>Remover o app no Instagram</h2>
      <p>
        Você também pode remover o acesso do WolFlow direto no Instagram, em{" "}
        <strong>Configurações &gt; Apps e sites</strong>.
      </p>
    </PaginaLegal>
  );
}
