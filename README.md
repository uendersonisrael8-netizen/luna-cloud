# Luna Cloud

API ponte para o Gemini + página de chat ultraleve, feita para rodar de graça no Render.com e abrir no Safari de iPads antigos (iOS 5 / iOS 7, 256 MB de RAM).

- **Backend:** Node.js 22+, Express, dotenv, `sharp` (processamento de imagens no servidor), `ws` (WebSocket do modo de voz) e `@google/genai`.
- **Frontend:** um único HTML com CSS simples e JavaScript ES5 (`XMLHttpRequest`, `FileReader` e canvas), sem bibliotecas, imagens ou fontes externas.
- **Visão:** aceita imagens JPEG, PNG, WebP ou GIF (até 4 MB), redimensiona para no máximo 512×512 px no servidor e envia ao Gemini como conteúdo multimodal (objetos, animais, pessoas, ambientes, OCR, screenshots, documentos e gráficos).
- **Tempo real:** injeta data/hora no fuso de Brasília no prompt; tenta a ferramenta oficial `google_search` do Gemini e, se ela falhar ou estiver sem cota, usa ferramentas locais com Open-Meteo (clima), Bing RSS, Wikipédia e Google Notícias, devolvendo também a lista de `fontes`.
- **Contexto:** cada sessão guarda as últimas **10 mensagens** (5 perguntas + 5 respostas) em memória. Imagens não ficam guardadas em base64 no histórico; apenas o texto da conversa.
- **Modelo (texto):** `gemini-3.5-flash-lite` com raciocínio mínimo (rápido e adequado ao plano gratuito). O `gemini-2.5-flash` não está mais disponível para novas chaves (a API retorna HTTP 404 e recomenda o `gemini-3.5-flash-lite`).
- **Modo de voz:** Gemini Live API oficial (`BidiGenerateContent`, API `v1beta`), modelo `gemini-live-1`, voz `Kore` em `pt-BR`, áudio nativo do Google (entrada PCM 16-bit 16 kHz mono, saída PCM 16-bit 24 kHz mono), com escuta contínua por detecção automática de fala (VAD), transcrições, interrupção (barge-in) e retomada de sessão. Nenhum serviço externo de STT/TTS é usado. A Luna só responde a fala real captada pelo microfone; silêncio, ruído e áudio vazio não geram resposta, e após cada resposta ela volta sozinha ao estado de escuta.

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
    LunaChatViewController.* tela de chat, configuração do servidor e modo de voz
    LunaVoiceClient.*        captura/reprodução PCM (AudioQueue) e protocolo de voz
    LunaVoiceSocket.*        cliente WebSocket (RFC 6455) em NSStream/CFStream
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

Recebe texto, imagem ou os dois juntos:

```json
{ "mensagem": "Olá, Luna!" }
```

```json
{
  "mensagem": "O que está escrito nesta imagem?",
  "imagem": "data:image/jpeg;base64,/9j/4AAQ..."
}
```

O campo `imagem` é opcional e aceita base64 puro ou data URL (`data:image/jpeg;base64,...`). Formatos aceitos: JPEG, PNG, WebP e GIF, com até 4 MB depois de decodificada (limite total do corpo JSON: 6 MB). O servidor valida os bytes mágicos, redimensiona para no máximo 512×512 px, converte para JPEG e descarta o base64 ao montar o histórico. Se a mensagem vier vazia com imagem, a Luna usa um pedido padrão de descrição detalhada.

Responde:

```json
{
  "resposta": "Olá! Como posso ajudar?",
  "fontes": [
    { "titulo": "Open-Meteo (clima em tempo real)", "url": "https://open-meteo.com/" }
  ]
}
```

`fontes` só aparece quando a resposta usou dados pesquisados. A resposta vem em texto simples, sem Markdown, com limite de 2.000 caracteres por mensagem. O histórico fica em memória por sessão (identificada por cookie `HttpOnly` na página web; chamadas diretas sem cookie usam uma sessão anônima compartilhada) e é apagado quando o serviço reinicia ou hiberna.

Erros de validação retornam JSON `{ "erro": "..." }` com status 400 (dados inválidos), 413 (mensagem/imagem/corpo grande demais) ou 415 (formato de imagem não suportado). Falhas do Gemini retornam 429, 502, 503 ou 504 sem expor detalhes internos.

Exemplo com `curl`:

```bash
curl -X POST http://localhost:3000/chat \
  -H "Content-Type: application/json" \
  -d "{\"mensagem\":\"Olá, Luna!\"}"
```

### Pesquisa e dados em tempo real

1. O sistema injeta no prompt a data e a hora atuais no horário de Brasília (`America/Sao_Paulo`).
2. Para perguntas que pedem dados atuais (clima, notícias, preços, lançamentos, esportes etc.), o servidor tenta primeiro a ferramenta oficial `google_search` do Gemini.
3. Se a ferramenta do Google falhar (por exemplo, HTTP 429 de cota do plano gratuito), o servidor pausa novas tentativas por 10 minutos e usa ferramentas locais por function calling:
   - `consultar_clima`: geocodificação e previsão na Open-Meteo (sem chave, em tempo real).
   - `pesquisar_web`: Bing RSS, Wikipédia em português e Google Notícias (para consultas de notícias), com timeout de 8 segundos por fonte.
4. As fontes usadas são devolvidas em `fontes` e exibidas junto da resposta no web app e no app nativo.

### Interface web (Safari iOS 7 e navegadores modernos)

- HTML/CSS/JavaScript ES5 puro (`var`, `function`, `XMLHttpRequest`, `FileReader` e canvas), sem `fetch`, `const`/`let`, `async`/`await`, setas ou template strings.
- Campo de arquivo `accept="image/*"` adaptado ao Safari antigo: a imagem é lida com `FileReader`, desenhada em canvas com no máximo 512 px e exportada como JPEG 0,6 antes do envio; o backend refaz o processamento com `sharp`.
- Miniatura de prévia com botão de remover, miniatura no balão do usuário, indicador de atividade ("Analisando imagem...", "Buscando dados..." ou "Luna está digitando...") e lista de fontes com links clicáveis abaixo da resposta.
- Se o navegador não tiver `FileReader` ou canvas, o envio de texto continua funcionando e uma mensagem explica que fotos não são suportadas naquele navegador.
- O histórico da conversa permanece na tela e no servidor durante a sessão; "Nova conversa" abre `/?novo=1` e reinicia o cookie de sessão.
- **Conexão automática:** ao abrir, o web app consulta `GET /ping` na mesma origem e mostra no topo o indicador **Conectando...**, **Conectado** ou **Servidor indisponível**. A verificação se repete a cada 25 segundos (e ao voltar o foco ou a internet), com reconexão automática em backoff de 5 a 30 segundos em caso de falha; uma resposta válida de `/chat` também confirma a conexão.

### Modo de voz (`GET /voice` — WebSocket)

O botão preto circular com microfone ao lado do campo inicia a conversa por voz. O cliente abre um WebSocket em `/voice` (no mesmo servidor HTTP) e troca mensagens JSON; o servidor conecta à Gemini Live API usando a chave `GEMINI_API_KEY` apenas no backend (nunca no frontend):

- Cliente → servidor: `{"type":"audio","data":"<base64 PCM16 16 kHz mono>"}` e `{"type":"stop"}`. O servidor **não aceita mensagens de texto nem eventos de fim de áudio** no modo de voz: a única forma de ativar uma resposta é o áudio PCM real do microfone; trechos vazios ou com tamanho inválido são descartados.
- Servidor → cliente: `ready`, `audio` (base64 PCM16 24 kHz mono), `input_transcript` (incremental), `output_transcript` (incremental), `interrupted`, `turn_complete`, `resumption` (handle), `go_away`, `reconnecting`, `notice`, `error`, `closed`.
- **Conversa contínua e natural:** depois de `ready`, o cliente transmite continuamente o áudio real do microfone. O VAD automático da própria Live API fica configurado com `startOfSpeechSensitivity: START_SENSITIVITY_LOW` (menos sensível a ruído/silêncio), `endOfSpeechSensitivity: END_SENSITIVITY_LOW`, `prefixPaddingMs: 250` e `silenceDurationMs: 700`: a Luna só começa a responder quando há fala de verdade e conclui o turno após uma pausa natural de ~0,7 s. A instrução de sistema também reforça que ela deve ficar em silêncio diante de silêncio, ruído ou áudio vazio.
- O cliente web mostra o estado (**Ouvindo**, **Ouvindo você...**, **Luna está falando...**) e só volta a "Ouvindo" quando o último trecho de áudio termina de tocar, automaticamente. Se o navegador confirmar `echoCancellation` no microfone, ele continua enviando áudio durante a fala da Luna para permitir interrupção (barge-in); se não confirmar, o envio do microfone é pausado enquanto ela fala e retomado sozinho ao final, evitando que a Luna responda à própria voz no alto-falante.
- `?resume=<handle>` na URL ou o handle guardado no servidor permite retomar a sessão após queda; o servidor também reconecta sozinho até 2 vezes e o cliente reconecta com backoff curto.
- Limites de proteção: até 20 sessões simultâneas no servidor, 2 por IP, 12 início por minuto por IP, 10 minutos por conversa, 256 KB por mensagem e heartbeat ping/pong. Ao encerrar ou sair, o socket e a sessão Gemini são fechados.
- A conversa por voz usa a personalidade da Luna e os trechos recentes do chat de texto como contexto; não há ferramentas de busca por voz (a Luna avisa e sugere perguntar por texto).
- **Safari iOS 7 / iPad 1:** esse Safari não oferece `getUserMedia` nem Web Audio para captura de microfone em páginas web. O botão de voz detecta a falta de suporte e mostra uma explicação honesta, mantendo o chat por texto intacto. No iPad 1, a voz real funciona pelo app nativo (`app-ios`), que captura e reproduz PCM com AudioQueue e fala WebSocket próprio (NSStream/CFStream).
- O `cloudflare-worker.js` também encaminha o upgrade WebSocket de `/voice` para o Render (`fetch` com `Upgrade: websocket` e `response.webSocket`), mantendo o HTTP atual intacto.

### Outras rotas

- `GET /` — interface do chat.
- `GET /?novo=1` — inicia uma nova conversa (novo cookie de sessão).
- `GET /health` — verificação simples de saúde (`{ "ok": true, "servico": "luna-cloud" }`).
- `GET /ping` — verificação leve usada pelo keepalive (`{ "ok": true }`).

### Novas rotas: busca web, vídeo e navegador leve

#### `GET /search?q=...`

Busca na web usando DuckDuckGo HTML (sem chave de API paga) e retorna JSON limpo com títulos, links e resumos:

```json
{
  "consulta": "clima hoje são paulo",
  "resultados": [
    { "titulo": "Clima em São Paulo", "link": "https://...", "resumo": "..." }
  ],
  "observacao": "Resultados públicos obtidos via DuckDuckGo HTML."
}
```

#### `GET /video?q=...` ou `GET /video?url=...`

Extrai a URL direta de stream de vídeo compatível com o iPad 1 (MP4, codec H.264 + áudio AAC, até 720p) usando `yt-dlp`. Requer o binário `yt-dlp` instalado no servidor (veja abaixo).

```json
{
  "url": "https://r1---sn-....googlevideo.com/videoplayback?...&mp4",
  "titulo": "Nome do vídeo",
  "formato": "mp4/h264/aac",
  "resolucao_max": "720p"
}
```

- Se `q` for informado, busca no YouTube via `ytsearch1:`.
- Se `url` for informado, extrai diretamente dessa URL (YouTube, Vimeo, etc.).

#### `GET /browse?url=...`

Proxy de navegador leve (modo leitura) para iOS 7 / iPad 1. Baixa a página no servidor (resolvendo TLS 1.2/1.3 e HTTPS moderno), remove scripts, estilos, iframes, anúncios e outros elementos pesados, e devolve HTML básico formatado para o Safari antigo abrir sem erros de certificado SSL.

**Dependência no servidor (Render ou local):** o extrator de vídeo precisa do `yt-dlp` instalado. No Docker/Render, adicione ao seu `Dockerfile` ou `render.yaml`:

```dockerfile
RUN apt-get update && apt-get install -y python3 python3-pip ffmpeg \
  && pip3 install yt-dlp
```

Sem o `yt-dlp`, a rota `/video` retorna erro 502 informando que o extrator não está disponível; as demais rotas continuam funcionando normalmente.

### Fluxo no app nativo (iOS 7 / iPad 1)

Quando a resposta da IA contém as tags `[BUSCAR_WEB: termo]` ou `[BUSCAR_VIDEO: termo]`, o servidor processa as tags automaticamente e retorna os resultados nos campos `busca_web` e `busca_video` do JSON de `/chat`. O app nativo:

1. Exibe os resultados de busca web como uma lista numerada na conversa.
2. Abre o vídeo no player nativo `MPMoviePlayerController` (sem UIWebView), direto da URL `.mp4` do servidor.
3. Abre qualquer link da web em um `UIWebView` próprio que carrega `GET /browse?url=...` do servidor, evitando erros de certificado SSL no Safari antigo.

A navegação e o player são liberados da memória no `didReceiveMemoryWarning` para proteger os 256 MB de RAM do iPad 1.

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

## Testes e limitações conhecidas

- Testado localmente com Node.js 22: conversa normal, memória de histórico, visão com OCR em imagem JPEG (data URL e base64 puro), descrição de imagem sem texto, clima via Open-Meteo, notícias via Google Notícias/Bing/Wikipédia, exibição de `fontes`, validações 400/413/415 e rota 404.
- Conexão automática testada com `/ping` real (Render e Worker) e com o HTML validado como ES5; o app nativo foi compilado no GitHub Actions (build do IPA) e a descoberta de URL usa os endereços reais publicados do Worker e do Render.
- A ferramenta `google_search` do Gemini retornou HTTP 429 (cota do plano gratuito da chave usada) durante os testes; o servidor detecta, pausa a tentativa por 10 minutos e usa o fallback local. Quando a cota do Google Search estiver disponível, ela é usada automaticamente.
- O Safari do iOS 7 e o iPad 1 físico não foram testados diretamente nesta máquina (Windows). O HTML foi validado como ES5 e usa apenas APIs suportadas pelo Safari iOS 7 (`XMLHttpRequest`, `FileReader`, canvas, `JSON`); recomenda-se um teste final no aparelho com o IPA gerado pelo GitHub Actions.
- Modo de voz: o proxy `/voice` foi testado localmente de ponta a ponta (conexão Live real com `gemini-live-1`). Com áudio de fala real em PCM 16 kHz, foram validadas duas falas consecutivas na mesma sessão, com transcrição em pt-BR, resposta em áudio PCM e retorno automático ao turno seguinte; silêncio digital, ruído de baixo/médio nível e tons puros não geraram resposta. A captura real de microfone no navegador e no iPad físico, o barge-in com áudio real e o proxy WebSocket do Worker em produção dependem de teste no aparelho/rede real; o Safari iOS 7 não tem captura de microfone via web (use o app nativo).
- No app nativo, as fontes são exibidas como texto (títulos e URLs) em uma mensagem de aviso; não há links clicáveis nem seleção de texto no iOS 7. No web app os links são clicáveis.
- O app nativo envia as requisições sem cookie de sessão, então usa a sessão anônima do servidor (comportamento já existente); o botão "+" limpa apenas a conversa local.
- O plano gratuito do Render hiberna e apaga o histórico em memória; a primeira resposta após acordar pode demorar até cerca de 1 minuto.

## App nativo iOS (iPad 1)

O projeto `app-ios/` é um app Objective-C puro feito com [Theos](https://theos.dev), sem Storyboards e sem dependências externas, voltado ao iPad 1 (ARMv7, iOS 5.1.1 ou iOS 7):

- Interface escura e simples: área de conversa, campo de texto, botão **Enviar**, botão de anexo (clipe 📎) dentro da pílula de texto, botão **Configurar Servidor** (engrenagem) no topo e **botão preto circular com microfone** ao lado do campo.
- **Modo de voz nativo (versão 2.11):** o botão de microfone pede permissão (quando o sistema exige), captura PCM 16 kHz mono via AudioQueue, envia pelo WebSocket `/voice` e reproduz o áudio PCM 24 kHz da Luna; um painel acima do campo mostra a transcrição em tempo real, o estado (**Ouvindo — fale com a Luna**, **Ouvindo você...**, **Luna está falando...**) e o botão **Encerrar**. A conversa é contínua: após a resposta, o app espera o último buffer de áudio tocar, faz uma pequena pausa de segurança e volta sozinho ao estado de escuta. Como o iPad 1 não tem cancelamento de eco confiável no AudioQueue, o microfone continua capturando, mas não é enviado ao servidor enquanto a Luna fala, impedindo que ela responda à própria voz; a conversa para ao ir para segundo plano ou tocar em "+". Em aparelhos sem permissão de microfone, o app explica e mantém o chat por texto.
- **Conexão automática:** ao abrir, o app testa `GET /ping` nos endereços reais configurados em `Info.plist` (`LunaAutoServerURLs`) e no fallback embutido — primeiro o Worker HTTP `http://luna-ipad.uendersonisrael11.workers.dev` (compatível com o iPad 1), depois o Worker HTTPS e o Render `https://luna-cloud-1sta.onrender.com`. O primeiro que responder `{"ok":true}` é salvo em `NSUserDefaults` e usado no `POST /chat`.
- **Indicador e reconexão:** o cabeçalho mostra **Conectando...**, **Conectado** ou **Servidor indisponível**; o envio só é liberado quando conectado. O app verifica a saúde a cada 20 segundos, ao voltar do segundo plano, e ao falhar uma mensagem ou o ping agenda reconexão automática com backoff de 3 a 30 segundos.
- **Configuração manual (fallback):** a engrenagem abre a janela **Configurar Servidor** apenas quando você toca nela ou se nenhum endereço for descoberto. A URL manual fica salva em `NSUserDefaults` e tem prioridade sobre a detecção automática; se você colar a URL com `/chat` no final, o app remove o sufixo. Salvar com o campo vazio apaga a configuração manual e volta a detectar o servidor automaticamente.
- As mensagens são enviadas por `POST /chat` com `{"mensagem":"..."}` (e `"imagem":"<base64>"` quando há foto) usando `NSURLConnection`.
- **Anexar imagem:** o botão de clipe abre `UIImagePickerController` na galeria (em `UIPopoverController` no iPad). A foto é redimensionada para no máximo 512×512 px e comprimida em JPEG 0,5 em segundo plano; uma miniatura leve de até 150 px aparece na prévia acima do campo e no balão da conversa. O `NSData` grande é liberado logo após montar a requisição.
- **Indicadores:** a linha de digitação mostra "Analisando imagem...", "Buscando dados..." ou "Luna está digitando..." conforme o envio, sem bloquear a interface.
- **Fontes:** quando o servidor devolve `fontes`, o app mostra os títulos e links em uma mensagem de aviso abaixo da resposta (os links são texto copiável por leitura; não são clicáveis no app nativo).
- O app abre já com uma saudação, conecta-se sozinho e mostra avisos no próprio chat em caso de erro de rede ou resposta inválida, tentando reconectar automaticamente.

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

Ela escuta em `http://0.0.0.0:8080` e imprime o endereço local para colocar no botão **Configurar Servidor** do app (sem `/chat`, ex.: `http://192.168.18.12:8080`). O app conecta sozinho ao Worker/Render por padrão; use a engrenagem apenas para trocar para a ponte local (e salve vazio depois para voltar à detecção automática). O PC e o iPad precisam estar na mesma rede Wi-Fi e o Node.js precisa ser permitido no firewall do Windows (rede privada). Sem argumento, o destino padrão é `https://luna-cloud-1sta.onrender.com`.

**2. Na nuvem (sem PC ligado):** `cloudflare-worker.js` é um Cloudflare Worker pronto, configurado em `wrangler.toml` com o nome `luna-ipad`. Para publicar:

```bash
npx wrangler login
npx wrangler deploy
```

O Worker publicado fica em `http://luna-ipad.uendersonisrael11.workers.dev` (HTTP sem redirecionamento) e repassa as requisições para `https://luna-cloud-1sta.onrender.com`. Essa é a primeira URL testada automaticamente pelo app nativo; se precisar mudar o Worker de conta ou nome, atualize `LunaAutoServerURLs` em `app-ios/Resources/Info.plist` e as constantes `kLunaDefaultWorker*`/`kLunaDefaultRenderURL` em `LunaChatViewController.m`.

### Hibernação do Render e respostas de emergência

- Quando o Render está dormindo ou retorna status diferente de 200, HTML, JSON inválido/sem `resposta`, redirecionamento, falha de rede ou timeout, o Worker devolve **HTTP 200** com o JSON `{"resposta":"Estou acordando o servidor, mande sua mensagem novamente em 20 segundos!"}`. Assim o app do iPad não mostra "resposta inválida".
- Exceção: erros de validação do `/chat` (HTTP 400, 413, 415 ou 429 com JSON `erro`) são repassados com o status e o JSON originais, para o app mostrar o motivo real (imagem inválida, grande demais etc.).
- `GET /ping` no `server.js` responde `{"ok":true}` e é leve (não chama o Gemini).
- O workflow `.github/workflows/keepalive.yml` pinga `https://luna-cloud-1sta.onrender.com/ping` a cada 5 minutos usando o cron gratuito do GitHub Actions em repositório público. Para disparar na hora: aba **Actions → Manter Render acordado → Run workflow**.
- Alternativa com UptimeRobot (grátis): crie a conta, clique em **Add New Monitor → HTTP(s)**, use a URL `https://luna-cloud-1sta.onrender.com/ping`, intervalo **5 minutes**, salve. O monitor mantém o serviço acordado mesmo sem o GitHub Actions.
