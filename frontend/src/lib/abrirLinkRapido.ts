// Redirecionamento rápido dos links públicos /l/... (pedido da dona, 03/12): um script pequeno no <head> da rota que
// pede o destino à Edge mw-link e troca a página ANTES de o app (TanStack, React e o resto do bundle) terminar de
// baixar e iniciar. É o mesmo pedido de lib/abrirLink.ts (mesmo corpo, mesmas regras de formato, prazo de 8 s, só destino
// http ou https, sem cookie, sem referrer); se o script não conseguir, a página do app segue como antes.
// O resultado fica em window.__wfLink ({ chave, resultado: Promise<ResultadoLink> }) e o AbrirLink reaproveita esse
// mesmo pedido: nunca sai um segundo pedido (o clique não é gravado duas vezes) e o erro aparece como sempre.
import { SUPABASE_URL } from "@/lib/config";

export type LinkRapido = { chave: string; resultado: Promise<unknown> };

declare global {
  interface Window {
    __wfLink?: LinkRapido;
  }
}

const SCRIPT = `(function(){try{
var p=location.pathname.split("/").filter(Boolean);
if(p[0]!=="l"||p.length<2||p.length>3)return;
var C=/^[A-Za-z0-9]{10}$/,N=/^[a-z0-9]+(?:-[a-z0-9]+)*$/;
var nome=function(v){return v.length<=40&&N.test(v)};
var corpo,chave;
if(p.length===2){if(!C.test(p[1]))return;corpo={code:p[1]};chave=p[1];}
else{if(!nome(p[1])||!(nome(p[2])||C.test(p[2])))return;corpo={tipo:"l",loja:p[1],nome:p[2]};chave="l/"+p[1]+"/"+p[2];}
var ctl=new AbortController();var t=setTimeout(function(){ctl.abort()},8000);
var r=fetch(__URL__,{method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify(corpo),credentials:"omit",cache:"no-store",referrerPolicy:"no-referrer",signal:ctl.signal})
.then(function(res){
if(res.status===404)return{falha:"nao_encontrado"};
return res.json().catch(function(){return null}).then(function(j){
if(res.status!==200||!j||typeof j.url!=="string")return res.status===200?{falha:"nao_encontrado"}:{falha:"rede"};
try{var pr=new URL(j.url).protocol;if(pr==="http:"||pr==="https:")return{url:j.url}}catch(e){}
return{falha:"nao_encontrado"}})})
.catch(function(){return{falha:"rede"}})
.then(function(x){clearTimeout(t);if(x.url)location.replace(x.url);return x});
window.__wfLink={chave:chave,resultado:r};
}catch(e){}})();`;

/** O script para o head das rotas /l/...: troca só o endereço da Edge (vem do .env pelo config.ts). */
export const scriptAbrirLinkRapido = SCRIPT.replace(
  "__URL__",
  JSON.stringify(`${SUPABASE_URL}/functions/v1/mw-link`),
);
