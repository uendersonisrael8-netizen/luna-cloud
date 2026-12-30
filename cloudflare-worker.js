/**
 * Cloudflare Worker: ponte HTTP -> HTTPS para o iPad 1 / iOS 7.
 *
 * Cole este arquivo no editor do Worker. O destino padrão é o serviço
 * https://luna-cloud-1sta.onrender.com (ajuste TARGET_URL se precisar trocar).
 *
 * O Worker responde na mesma conexão HTTP recebida (sem redirecionar para
 * HTTPS) e repassa a requisição para o Render via HTTPS.
 */

const TARGET_URL = 'https://luna-cloud-1sta.onrender.com';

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

export default {
  async fetch(request) {
    const target = new URL(TARGET_URL);
    const targetBasePath = target.pathname.replace(/\/+$/, '');
    const incoming = new URL(request.url);
    const targetUrl = target.origin + targetBasePath + incoming.pathname + incoming.search;

    const requestHeaders = new Headers();
    request.headers.forEach((value, key) => {
      const lower = key.toLowerCase();
      if (HOP_BY_HOP.has(lower)) return;
      if (lower === 'host' || lower === 'accept-encoding') return;
      if (lower === 'x-forwarded-proto' || lower === 'x-forwarded-host' || lower === 'forwarded') return;
      requestHeaders.set(key, value);
    });
    requestHeaders.set('Host', target.host);
    requestHeaders.set('X-Forwarded-Proto', 'https');
    requestHeaders.set('Accept-Encoding', 'identity');

    const method = request.method.toUpperCase();
    const init = {
      method: method,
      headers: requestHeaders,
      redirect: 'manual'
    };
    if (method !== 'GET' && method !== 'HEAD') {
      init.body = await request.arrayBuffer();
    }

    let upstream;
    try {
      upstream = await fetch(targetUrl, init);
    } catch (error) {
      return new Response(JSON.stringify({ erro: 'A ponte Worker nao conseguiu conectar ao servidor.' }), {
        status: 502,
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store'
        }
      });
    }

    const responseHeaders = new Headers();
    upstream.headers.forEach((value, key) => {
      const lower = key.toLowerCase();
      if (HOP_BY_HOP.has(lower)) return;
      if (lower === 'strict-transport-security' || lower === 'alt-svc') return;
      if (lower === 'content-security-policy' || lower === 'content-security-policy-report-only') return;
      if (lower === 'location') {
        try {
          const location = new URL(value, target.origin + '/');
          if (location.origin === target.origin) {
            responseHeaders.set(key, location.pathname + location.search + location.hash);
          } else {
            responseHeaders.set(key, value);
          }
        } catch (error) {
          responseHeaders.set(key, value);
        }
        return;
      }
      responseHeaders.set(key, value);
    });

    const body = upstream.status === 204 || upstream.status === 304 ? null : upstream.body;
    return new Response(body, {
      status: upstream.status,
      statusText: upstream.statusText,
      headers: responseHeaders
    });
  }
};
