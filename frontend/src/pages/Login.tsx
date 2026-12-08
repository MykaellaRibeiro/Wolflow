import { useEffect, useRef, useState, type FormEvent } from "react";
import { Navigate } from "@tanstack/react-router";

import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Logo } from "@/components/brand/Logo";
import {
  BotaoPrincipal,
  Destaque,
  CardWf,
  Esqueleto,
  MensagemErro,
  campo,
} from "@/components/wolflow/base";
import { useSession } from "@/hooks/useSession";
import { ApiError, signIn } from "@/lib/api";

type FieldErrors = { email?: string | undefined; password?: string | undefined };

// Campo do pacote; travado no "Entrando", o campo não esmaece, como na referência.
const inputClass = `${campo} disabled:opacity-100`;

// Enquanto a sessão é lida (no servidor e até o efeito rodar), o cartão aparece em esqueleto: quem já entrou não vê
// o formulário antes de ir para o início, e o formulário só existe depois de a página hidratar.
function LoginEsqueleto() {
  return (
    <main className="flex min-h-dvh flex-col">
      <div className="grid flex-1 place-items-center px-4 py-12">
        <CardWf
          className="flex w-full max-w-[400px] flex-col gap-6 rounded-panel p-7"
          role="status"
          aria-busy="true"
          aria-label="Carregando"
        >
          <Esqueleto className="h-10 w-40 self-center rounded-lg" />
          <div className="flex flex-col gap-2.5">
            <Esqueleto className="h-9 w-4/5" />
            <Esqueleto className="h-4 w-3/5" />
          </div>
          <div className="flex flex-col gap-4">
            <Esqueleto className="h-[42px] rounded-lg" />
            <Esqueleto className="h-[42px] rounded-lg" />
            <Esqueleto className="mt-1 h-11 rounded-lg" />
          </div>
        </CardWf>
      </div>
    </main>
  );
}

export function Login() {
  const { session, loading } = useSession();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [fieldErrors, setFieldErrors] = useState<FieldErrors>({});
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const emailRef = useRef<HTMLInputElement>(null);
  const passwordRef = useRef<HTMLInputElement>(null);

  // Depois de um erro, o foco volta para a senha (o botão perdeu o foco ao ser travado).
  useEffect(() => {
    if (error) passwordRef.current?.focus();
  }, [error]);

  if (session) return <Navigate to="/" replace />;
  if (loading) return <LoginEsqueleto />;

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const errors: FieldErrors = {};
    if (!email.trim()) errors.email = "Informe seu e-mail";
    if (!password) errors.password = "Informe sua senha";
    setFieldErrors(errors);
    setError(null);

    if (errors.email) return emailRef.current?.focus();
    if (errors.password) return passwordRef.current?.focus();

    setSubmitting(true);
    try {
      await signIn(email.trim(), password);
      // A sessão nova chega pelo useSession e o <Navigate> leva para /.
    } catch (err) {
      setError(
        err instanceof ApiError
          ? err.message
          : "Não foi possível entrar agora. Tente de novo em instantes.",
      );
      setSubmitting(false);
    }
  }

  const passwordDescribedBy =
    [fieldErrors.password && "senha-erro", error && "login-erro"].filter(Boolean).join(" ") ||
    undefined;

  return (
    <main className="flex min-h-dvh flex-col">
      <div className="relative grid flex-1 place-items-center overflow-hidden px-4 py-12">
        {/* Orb única, elíptica, embaixo no centro */}
        <div
          aria-hidden
          className="pointer-events-none absolute -bottom-20 left-1/2 h-[500px] w-[900px] max-w-[160vw] -translate-x-1/2 rounded-full bg-[radial-gradient(ellipse_at_center_bottom,hsl(var(--flame)/0.22)_0%,hsl(var(--primary)/0.10)_35%,transparent_70%)] blur-[40px]"
        />
        <CardWf className="relative flex w-full max-w-[400px] flex-col gap-6 rounded-panel p-7">
          <Logo variante="conjunto" grande className="self-center" />
          <div className="flex flex-col gap-1.5">
            <h1 className="font-display text-[38px] font-normal text-title leading-[1.02] tracking-[-0.02em]">
              Bom te ver <Destaque>de volta</Destaque>
            </h1>
            <p className="text-pretty text-[15px] text-muted-foreground">
              Entre com o e-mail e a senha da sua conta WolFlow.
            </p>
          </div>

          <form method="post" noValidate onSubmit={handleSubmit} aria-busy={submitting}>
            <fieldset disabled={submitting} className="flex min-w-0 flex-col gap-4">
              <div className="flex flex-col gap-1.5">
                <Label htmlFor="email" className="text-[13px] font-medium">
                  E-mail
                </Label>
                <Input
                  ref={emailRef}
                  id="email"
                  name="email"
                  type="email"
                  inputMode="email"
                  autoComplete="email"
                  autoCapitalize="none"
                  spellCheck={false}
                  value={email}
                  onChange={(e) => {
                    setEmail(e.target.value);
                    if (fieldErrors.email) setFieldErrors((f) => ({ ...f, email: undefined }));
                  }}
                  aria-invalid={Boolean(fieldErrors.email)}
                  aria-describedby={fieldErrors.email ? "email-erro" : undefined}
                  className={inputClass}
                />
                {fieldErrors.email && (
                  <MensagemErro id="email-erro">{fieldErrors.email}</MensagemErro>
                )}
              </div>

              <div className="flex flex-col gap-1.5">
                <Label htmlFor="senha" className="text-[13px] font-medium">
                  Senha
                </Label>
                <Input
                  ref={passwordRef}
                  id="senha"
                  name="password"
                  type="password"
                  autoComplete="current-password"
                  value={password}
                  onChange={(e) => {
                    setPassword(e.target.value);
                    if (fieldErrors.password)
                      setFieldErrors((f) => ({ ...f, password: undefined }));
                  }}
                  aria-invalid={Boolean(fieldErrors.password || error)}
                  aria-describedby={passwordDescribedBy}
                  className={inputClass}
                />
                {fieldErrors.password && (
                  <MensagemErro id="senha-erro">{fieldErrors.password}</MensagemErro>
                )}
              </div>

              {error && (
                <MensagemErro id="login-erro" alerta>
                  {error}
                </MensagemErro>
              )}

              <BotaoPrincipal
                type="submit"
                carregando={submitting}
                textoCarregando="Entrando"
                className="mt-1 w-full"
              >
                Entrar
              </BotaoPrincipal>
            </fieldset>
          </form>
        </CardWf>
      </div>
    </main>
  );
}
