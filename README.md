# Luna Cloud

API ponte para o Gemini + página de chat ultraleve, feita para rodar de graça no Render.com e abrir no Safari de iPads antigos (iOS 5 / iOS 7, 256 MB de RAM).

- **Backend:** Node.js 22+, Express, dotenv e `@google/genai`.
- **Frontend:** um único HTML com CSS simples e JavaScript ES5 (`XMLHttpRequest`), sem bibliotecas, imagens ou fontes externas.
- **Contexto:** cada sessão guarda as últimas **10 mensagens** (5 perguntas + 5 respostas) em memória.
- **Modelo:** `gemini-3.5-flash-lite` com raciocínio mínimo (rápido e adequado ao plano gratuito). O `gemini-2.5-flash` não está mais disponível para novas chaves (a API retorna HTTP 404 e recomenda o `gemini-3.5-flash-lite`).

## Estrutura

```text
luna-cloud/
  public/index.html          interface do chat (HTML + CSS + JS ES5)
  server.js                  servidor Express, rotas e integração com o Gemini
  app-ios/                   app nativo Objective-C (Theos, iPad 1 / iOS 5.1+)
    Makefile                 alvo armv7, SDK 7.1, pacote IPA
    control                  metadados do pacote
    main.m                   ponto de entrada
    LunaAppDelegate.*        janela e inicialização
    LunaChatViewController.* tela de chat e configuração do servidor
    Resources/Info.plist     configurações do app (sem Storyboards)
    Resources/Icon-*.png     ícones do app
  .github/workflows/build-ipa.yml  gera o artefato LunaIA.ipa no GitHub Actions
  .env                       sua chave local (IGNORADO pelo Git)
  .env.example               modelo de exemplo para o GitHub
  .gitignore                 ignora node_modules, .env e artefatos de build
  package.json
  README.md
```

## Rodar localmente

Requisitos: Node.js 22 ou mais recente.

```bash
npm install
npm start
```

Abra `http://localhost:3000`.

O arquivo `.env` local já deve conter:

```env
GEMINI_API_KEY=sua_chave_do_google_ai_studio
```

Variável opcional: `PORT` (padrão `3000`). O modelo usado na chamada ao Gemini é fixo em `gemini-3.5-flash-lite`.

## API

### `POST /chat`

Recebe:

```json
{ "mensagem": "Olá, Luna!" }
```

Responde:

```json
{ "resposta": "Olá! Como posso ajudar?" }
```

A resposta vem em texto simples, sem Markdown, com limite de 2.000 caracteres por mensagem. O histórico fica em memória por sessão (identificada por cookie `HttpOnly` na página web; chamadas diretas sem cookie usam uma sessão anônima compartilhada) e é apagado quando o serviço reinicia ou hiberna.

Exemplo com `curl`:

```bash
curl -X POST http://localhost:3000/chat \
  -H "Content-Type: application/json" \
  -d "{\"mensagem\":\"Olá, Luna!\"}"
```

### Outras rotas

- `GET /` — interface do chat.
- `GET /?novo=1` — inicia uma nova conversa (novo cookie de sessão).
- `GET /health` — verificação simples de saúde (`{ "ok": true }`).

## Subir para o GitHub

O repositório local já está inicializado e com o primeiro commit feito. Crie um repositório **vazio** chamado `luna-cloud` no GitHub (sem README, sem .gitignore) e rode dentro da pasta `luna-cloud`:

```bash
git remote add origin https://github.com/SEU_USUARIO/luna-cloud.git
git push -u origin main
```

> Confirme que o `.env` nunca aparece no `git status` nem no GitHub. A chave deve existir apenas no seu computador e nas variáveis de ambiente do Render.

## Publicar no Render.com (plano gratuito)

1. Crie uma conta em [render.com](https://render.com) e entre com o GitHub.
2. Clique em **New +** → **Web Service**.
3. Escolha o repositório `luna-cloud` no GitHub.
4. Preencha:
   - **Language/Runtime:** Node
   - **Branch:** `main`
   - **Root Directory:** deixe vazio
   - **Build Command:** `npm install`
   - **Start Command:** `npm start`
   - **Instance Type:** Free
5. Em **Environment Variables**, adicione:
   - `GEMINI_API_KEY` = sua chave do Gemini (cole o valor; não envie o arquivo `.env`).
   - **Não** defina `PORT`: o Render injeta essa variável e o `server.js` já usa `process.env.PORT || 3000`.
6. Clique em **Create Web Service** e aguarde o deploy. A aplicação ficará disponível em `https://SEU-SERVICO.onrender.com`.
7. Teste abrindo a URL no computador e depois no iPad.

Observações do plano gratuito: o serviço hiberna após um período sem acesso (a primeira requisição seguinte pode demorar até cerca de 1 minuto) e o histórico em memória é perdido ao hibernar, reiniciar ou fazer um novo deploy.

## Cloudflare: TLS 1.0 para o Safari antigo (iOS 7)

O endereço padrão `*.onrender.com` usa TLS moderno e não permite escolher TLS 1.0. Para controlar isso, use um domínio próprio atrás do Cloudflare (plano gratuito):

1. No Render, abra seu serviço → **Settings** → **Custom Domains** e adicione seu domínio (ex.: `luna.seudominio.com`).
2. No Cloudflare, adicione o domínio, aponte os servidores DNS do registrador para os nameservers do Cloudflare e crie um registro **CNAME** para `SEU-SERVICO.onrender.com` com a nuvem laranja (**Proxied**).
3. No painel do Cloudflare, vá em **SSL/TLS → Overview** e selecione **Full (strict)**.
4. Vá em **SSL/TLS → Edge Certificates**.
5. Em **Minimum TLS Version**, selecione **TLS 1.0**.
6. Aguarde o certificado da borda ficar ativo (pode levar alguns minutos) e abra `https://luna.seudominio.com` no iPad.

Se mesmo com TLS 1.0 o iPad continuar reclamando do certificado, o problema costuma ser a cadeia de certificados: em **SSL/TLS → Edge Certificates**, troque a Certificate Authority (CA) do certificado Universal para **Google Trust Services** (mais compatível com aparelhos antigos) e aguarde a reemissão. O Cloudflare não consegue aplicar TLS 1.0 ao subdomínio `onrender.com`; é necessário o domínio próprio com proxy ativo.

> Segurança: TLS 1.0 é obsoleto. Ative-o apenas se precisar mesmo do iPad antigo e não use esse domínio para dados sensíveis. Se um dia o iPad deixar de ser usado, volte a Minimum TLS Version para **TLS 1.2** ou superior.

## App nativo iOS (iPad 1)

O projeto `app-ios/` é um app Objective-C puro feito com [Theos](https://theos.dev), sem Storyboards e sem dependências externas, voltado ao iPad 1 (ARMv7, iOS 5.1.1 ou iOS 7):

- Interface escura e simples: área de conversa, campo de texto, botão **Enviar** e botão **Configurar Servidor** no topo.
- A URL do servidor (ex.: `https://seu-app.onrender.com`) fica salva em `NSUserDefaults`; se você colar a URL com `/chat` no final, o app remove o sufixo automaticamente.
- As mensagens são enviadas por `POST /chat` com `{"mensagem":"..."}` usando `NSURLConnection` e a resposta `resposta` é exibida no chat.
- O app abre já com uma saudação e mostra avisos no próprio chat em caso de erro de rede, servidor não configurado ou resposta inválida.

O workflow `.github/workflows/build-ipa.yml` instala Theos, o toolchain iOS e o SDK `iPhoneOS7.1.sdk` em um runner Linux, compila com `ARCHS := armv7`, gera o pacote e publica o arquivo **`LunaIA.ipa`** como artefato do GitHub Actions (aba **Actions → Build iOS IPA → Artifacts**).

Para gerar localmente em Linux/macOS com Theos e o SDK 7.1 instalados:

```bash
cd app-ios
make package FINALPACKAGE=1
# o IPA fica em app-ios/packages/
```

O IPA gerado pelo Theos é assinado apenas com assinatura ad-hoc (`ldid`). Para instalar no iPad 1, use um iPad com jailbreak/AppSync ou assine o IPA com seu certificado antes de instalar.

### Ponte HTTP para iOS 7 (TLS antigo)

O iPad 1 / iOS 7 não consegue negociar TLS 1.2/1.3 com o Render. Há duas pontes HTTP → HTTPS prontas:

**1. Na rede local (PC ligado):** `ponte-ipad.js` usa somente módulos nativos do Node.js.

```bash
node ponte-ipad.js
# destino padrão: https://luna-cloud-1sta.onrender.com
# para trocar: TARGET_URL=https://outro-app.onrender.com node ponte-ipad.js
```

Ela escuta em `http://0.0.0.0:8080` e imprime o endereço local para colocar no botão **Configurar Servidor** do app (sem `/chat`, ex.: `http://192.168.18.12:8080`). O PC e o iPad precisam estar na mesma rede Wi-Fi e o Node.js precisa ser permitido no firewall do Windows (rede privada). Sem argumento, o destino padrão é `https://luna-cloud-1sta.onrender.com`.

**2. Na nuvem (sem PC ligado):** `cloudflare-worker.js` é um Cloudflare Worker pronto, configurado em `wrangler.toml` com o nome `luna-ipad`. Para publicar:

```bash
npx wrangler login
npx wrangler deploy
```

O Worker publicado fica em `http://luna-ipad.uendersonisrael11.workers.dev` (HTTP sem redirecionamento) e repassa as requisições para `https://luna-cloud-1sta.onrender.com`.

### Hibernação do Render e respostas de emergência

- Quando o Render está dormindo ou retorna status diferente de 200, HTML, JSON inválido/sem `resposta`, redirecionamento, falha de rede ou timeout, o Worker devolve **HTTP 200** com o JSON `{"resposta":"Estou acordando o servidor, mande sua mensagem novamente em 20 segundos!"}`. Assim o app do iPad não mostra "resposta inválida".
- `GET /ping` no `server.js` responde `{"ok":true}` e é leve (não chama o Gemini).
- O workflow `.github/workflows/keepalive.yml` pinga `https://luna-cloud-1sta.onrender.com/ping` a cada 5 minutos usando o cron gratuito do GitHub Actions em repositório público. Para disparar na hora: aba **Actions → Manter Render acordado → Run workflow**.
- Alternativa com UptimeRobot (grátis): crie a conta, clique em **Add New Monitor → HTTP(s)**, use a URL `https://luna-cloud-1sta.onrender.com/ping`, intervalo **5 minutes**, salve. O monitor mantém o serviço acordado mesmo sem o GitHub Actions.
