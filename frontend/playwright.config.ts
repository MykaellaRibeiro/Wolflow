import { defineConfig } from "@playwright/test";

// O Playwright 1.64.1 não tem opção de config para o error-context.md; esta variável impede que ele grave o
// retrato textual da página (aria snapshot, onde aparece o e-mail da sessão) no anexo de falha
// (node_modules/playwright/lib/index.js, _takePageSnapshot). Vale também nos workers, que leem esta config.
process.env["PLAYWRIGHT_NO_COPY_PROMPT"] = "1";

// Provas automatizadas (P0.7). O Chromium do Playwright não abre neste PC: os testes usam o Edge do sistema.
export default defineConfig({
  testDir: "tests/e2e",
  outputDir: "test-results",
  // Um teste de cada vez: os specs reais usam o mesmo login e o mesmo servidor; em paralelo, o login passa do prazo.
  workers: 1,
  reporter: [["list"], ["html", { outputFolder: "playwright-report", open: "never" }]],
  use: {
    baseURL: "http://localhost:8080",
    // Sem captura automática: em falha, o afterEach do teste anexa uma captura sanitizada.
    screenshot: "off",
    // Trace e vídeo desligados sempre, inclusive em retry: gravariam os valores digitados.
    trace: "off",
    video: "off",
  },
  webServer: {
    command: "node node_modules/vite/bin/vite.js dev --port 8080 --strictPort",
    url: "http://localhost:8080/login",
    reuseExistingServer: true,
    timeout: 90_000,
  },
  projects: [{ name: "edge", use: { channel: "msedge" } }],
});
