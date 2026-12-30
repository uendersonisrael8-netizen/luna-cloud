/**
 * Cloudflare Worker: ponte HTTP -> HTTPS para o iPad 1 / iOS 7.
 *
 * Destino padrão: https://luna-cloud-1sta.onrender.com
 *
 * O Worker responde na mesma conexão HTTP recebida (sem redirecionar para
 * HTTPS) e repassa a requisição para o Render via HTTPS.
 *
 * Se o Render estiver dormindo, responder com erro, redirecionamento ou HTML,
 * o Worker devolve sempre HTTP 200 com um JSON válido no formato esperado
 * pelo app ({"resposta":"..."}), evitando a mensagem de resposta inválida.
 * Exceção: erros de validação do /chat (400/413/415/429 com JSON {"erro":...})
 * são repassados com o status original para o app exibir o motivo real.
 * O corpo da requisição (incluindo imagens em base64) é repassado sem alteração.
 */

const TARGET_URL = 'https://luna-cloud-1sta.onrender.com';
const UPSTREAM_TIMEOUT_MS = 90000;
const MENSAGEM_ACORDANDO = 'Estou acordando o servidor, mande sua mensagem novamente em 20 segundos!';
const MENSAGEM_VOZ_INDISPONIVEL = 'O servidor de voz está indisponível agora. Tente novamente em instantes.';
const WEBSOCKET_CONNECT_TIMEOUT_MS = 15000;

const HOP_BY_HOP = new Set([
  'connection',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailers',
  'transfer-encoding',
  'upgrade'
]);

function respostaAcordando() {
  return new Response(JSON.stringify({ resposta: MENSAGEM_ACORDANDO }), {
    status: 200,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store'
    }
  });
}

function ehRespostaHtml(contentType, body) {
  if (/text\/html|application\/xhtml\+xml/i.test(contentType)) return true;
  const inicio = String(body || '').trimStart().slice(0, 200).toLowerCase();
  return inicio.startsWith('<!doctype html') || inicio.startsWith('<html');
}

function montarCabecalhosResposta(upstreamHeaders, target) {
  const headers = new Headers();
  upstreamHeaders.forEach((value, key) => {
    const lower = key.toLowerCase();
    if (HOP_BY_HOP.has(lower)) return;
    if (lower === 'strict-transport-security' || lower === 'alt-svc') return;
    if (lower === 'content-security-policy' || lower === 'content-security-policy-report-only') return;
    if (lower === 'content-length' || lower === 'content-encoding') return;
    if (lower === 'location') {
      try {
        const location = new URL(value, target.origin + '/');
        if (location.origin === target.origin) {
          headers.set(key, location.pathname + location.search + location.hash);
        } else {
          headers.set(key, value);
        }
      } catch (error) {
        headers.set(key, value);
      }
      return;
    }
    headers.set(key, value);
  });
  return headers;
}

function fecharComSeguranca(ws, code, reason) {
  if (!ws) return;
  try {
    const codigo = (typeof code === 'number' && code >= 1000 && code <= 4999 && code !== 1004 && code !== 1005 && code !== 1006 && code !== 1015)
      ? code
      : 1000;
    const texto = typeof reason === 'string' ? reason.slice(0, 120) : '';
    ws.close(codigo, texto);
  } catch (error) {}
}

function responderVozIndisponivel(server) {
  try {
    server.send(JSON.stringify({ type: 'error', message: MENSAGEM_VOZ_INDISPONIVEL }));
  } catch (error) {}
  fecharComSeguranca(server, 1011, 'indisponivel');
}

async function proxyVozWebSocket(request, target, targetBasePath, path, incoming) {
  const upgrade = (request.headers.get('Upgrade') || '').toLowerCase();
  if (upgrade !== 'websocket') {
    return new Response(JSON.stringify({ erro: 'Use WebSocket nesta rota.' }), {
      status: 426,
      headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' }
    });
  }

  const pair = new WebSocketPair();
  const client = pair[0];
  const server = pair[1];
  server.accept();

  const upstreamUrl = target.origin + targetBasePath + path + incoming.search;
  const headers = new Headers();
  headers.set('Upgrade', 'websocket');
  headers.set('Connection', 'Upgrade');
  headers.set('X-Forwarded-Proto', 'https');
  const clientIp = request.headers.get('CF-Connecting-IP');
  if (clientIp) headers.set('X-Forwarded-For', clientIp);
  const cookie = request.headers.get('Cookie');
  if (cookie) headers.set('Cookie', cookie);
  const userAgent = request.headers.get('User-Agent');
  if (userAgent) headers.set('User-Agent', userAgent);

  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), WEBSOCKET_CONNECT_TIMEOUT_MS);
  let upstreamResponse;
  try {
    upstreamResponse = await fetch(upstreamUrl, {
      headers: headers,
      signal: controller.signal
    });
  } catch (error) {
    clearTimeout(timeoutId);
    console.warn('[Luna Worker] Falha ao abrir WebSocket de voz no Render: ' + ((error && error.message) || 'erro'));
    responderVozIndisponivel(server);
    return new Response(null, { status: 101, webSocket: client });
  }
  clearTimeout(timeoutId);

  const upstream = upstreamResponse && upstreamResponse.webSocket ? upstreamResponse.webSocket : null;
  if (!upstream) {
    console.warn('[Luna Worker] Render nao aceitou o WebSocket de voz (status=' + (upstreamResponse ? upstreamResponse.status : 'sem resposta') + ').');
    responderVozIndisponivel(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  try {
    upstream.accept();
  } catch (error) {
    console.warn('[Luna Worker] Falha ao aceitar WebSocket do Render: ' + ((error && error.message) || 'erro'));
    responderVozIndisponivel(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  let encerrado = false;
  function encerrarAmbos(code, reason) {
    if (encerrado) return;
    encerrado = true;
    fecharComSeguranca(server, code, reason);
    fecharComSeguranca(upstream, code, reason);
  }

  server.addEventListener('message', (event) => {
    if (encerrado) return;
    try {
      upstream.send(event.data);
    } catch (error) {
      encerrarAmbos(1011, 'erro');
    }
  });
  upstream.addEventListener('message', (event) => {
    if (encerrado) return;
    try {
      server.send(event.data);
    } catch (error) {
      encerrarAmbos(1011, 'erro');
    }
  });
  server.addEventListener('close', (event) => {
    encerrarAmbos(event && event.code, event && event.reason);
  });
  upstream.addEventListener('close', (event) => {
    encerrarAmbos(event && event.code, event && event.reason);
  });
  server.addEventListener('error', () => {
    encerrarAmbos(1011, 'erro');
  });
  upstream.addEventListener('error', () => {
    encerrarAmbos(1011, 'erro');
  });

  return new Response(null, { status: 101, webSocket: client });
}

export default {
  async fetch(request) {
    const target = new URL(TARGET_URL);
    const targetBasePath = target.pathname.replace(/\/+$/, '');
    const incoming = new URL(request.url);
    const path = incoming.pathname || '/';
    const targetUrl = target.origin + targetBasePath + path + incoming.search;
    const method = request.method.toUpperCase();
    const ehChat = method === 'POST' && (path === '/chat' || path.endsWith('/chat'));
    const ehPing = method === 'GET' && (path === '/ping' || path.endsWith('/ping'));

    if (method === 'GET' && (path === '/voice' || path.endsWith('/voice'))) {
      return proxyVozWebSocket(request, target, targetBasePath, path, incoming);
    }

    const requestHeaders = {};
    request.headers.forEach((value, key) => {
      const lower = key.toLowerCase();
      if (HOP_BY_HOP.has(lower)) return;
      if (lower === 'host' || lower === 'accept-encoding') return;
      if (lower === 'x-forwarded-proto' || lower === 'x-forwarded-host' || lower === 'forwarded') return;
      requestHeaders[key] = value;
    });
    requestHeaders.Host = target.host;
    requestHeaders['X-Forwarded-Proto'] = 'https';
    requestHeaders['Accept-Encoding'] = 'identity';

    const init = {
      method: method,
      headers: requestHeaders,
      redirect: 'manual'
    };
    if (method !== 'GET' && method !== 'HEAD') {
      try {
        init.body = await request.arrayBuffer();
      } catch (error) {
        console.warn('[Luna Worker] Falha ao ler o corpo da requisicao; devolvendo fallback JSON 200.');
        return respostaAcordando();
      }
    }

    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), UPSTREAM_TIMEOUT_MS);

    let upstream;
    let rawBody = '';
    let contentType = '';
    try {
      upstream = await fetch(targetUrl, Object.assign({}, init, { signal: controller.signal }));
      contentType = upstream.headers.get('content-type') || '';
      rawBody = method === 'HEAD' ? '' : await upstream.text();
    } catch (error) {
      const motivo = error && error.name === 'AbortError'
        ? 'timeout'
        : (error && error.message) || 'falha de rede';
      console.warn('[Luna Worker] Render indisponivel (' + motivo + '); devolvendo fallback JSON 200.');
      return respostaAcordando();
    } finally {
      clearTimeout(timeoutId);
    }

    let jsonValido = false;
    let dados = null;
    try {
      dados = JSON.parse(rawBody);
      jsonValido = dados !== null && typeof dados === 'object' && !Array.isArray(dados);
    } catch (error) {
      jsonValido = false;
    }

    let respostaValida = jsonValido;
    if (ehChat) {
      respostaValida = jsonValido && typeof dados.resposta === 'string' && dados.resposta.trim().length > 0;
    } else if (ehPing) {
      respostaValida = jsonValido && dados.ok === true;
    }

    // Erros de validacao do /chat (mensagem vazia, imagem invalida/grande, limite
    // de uso) voltam como JSON amigavel com o status original para o app mostrar
    // o motivo real em vez da mensagem de servidor acordando.
    const erroClienteValido = ehChat &&
      upstream.status >= 400 && upstream.status < 500 && upstream.status !== 404 &&
      jsonValido && typeof dados.erro === 'string' && dados.erro.trim().length > 0;
    if (erroClienteValido) {
      const responseHeaders = montarCabecalhosResposta(upstream.headers, target);
      return new Response(rawBody, {
        status: upstream.status,
        statusText: upstream.statusText || 'Error',
        headers: responseHeaders
      });
    }

    if (upstream.status !== 200 || ehRespostaHtml(contentType, rawBody) || !respostaValida) {
      console.warn(
        '[Luna Worker] Render retornou status=' + upstream.status +
        ' content-type=' + (contentType || 'desconhecido') +
        '; devolvendo fallback JSON 200.'
      );
      return respostaAcordando();
    }

    const responseHeaders = montarCabecalhosResposta(upstream.headers, target);
    return new Response(method === 'HEAD' ? null : rawBody, {
      status: 200,
      statusText: upstream.statusText || 'OK',
      headers: responseHeaders
    });
  }
};
