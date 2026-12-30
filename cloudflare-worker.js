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
