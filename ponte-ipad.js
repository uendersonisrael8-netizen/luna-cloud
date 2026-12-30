'use strict';

/**
 * Ponte HTTP compatível com iPad 1 / iOS 7.
 *
 * O iPad fala HTTP puro (sem TLS) com este computador na rede local e a ponte
 * repassa a requisição para o servidor HTTPS no Render usando Node.js.
 *
 * Uso:
 *   node ponte-ipad.js                              (destino padrão: https://luna-cloud-1sta.onrender.com)
 *   node ponte-ipad.js https://SEU-APP.onrender.com
 *   TARGET_URL=https://SEU-APP.onrender.com node ponte-ipad.js
 *   PORT=8080 node ponte-ipad.js
 */

const http = require('http');
const https = require('https');
const os = require('os');

const HOST = '0.0.0.0';
const PORT = Number(process.env.PORT) || 8080;
const RAW_TARGET = process.env.TARGET_URL || process.argv[2] || 'https://luna-cloud-1sta.onrender.com';
const UPSTREAM_TIMEOUT_MS = 120000;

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

function normalizeTarget(raw) {
  let text = String(raw || '').trim();
  if (!text) return null;
  if (!/^https?:\/\//i.test(text)) text = 'https://' + text;
  text = text.replace(/\/+$/, '');
  if (/\/chat$/i.test(text)) text = text.slice(0, -5).replace(/\/+$/, '');

  let parsed;
  try {
    parsed = new URL(text);
  } catch (error) {
    return null;
  }
  if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') return null;
  if (!parsed.hostname) return null;
  return parsed;
}

const target = normalizeTarget(RAW_TARGET);
if (!target) {
  console.error('URL de destino invalida: ' + RAW_TARGET);
  console.error('Exemplo: node ponte-ipad.js https://seu-app.onrender.com');
  process.exit(1);
}
const TARGET_BASE_PATH = target.pathname.replace(/\/+$/, '');

function buildTargetPath(requestUrl) {
  const suffix = requestUrl && requestUrl.charAt(0) === '/' ? requestUrl : '/' + (requestUrl || '');
  return TARGET_BASE_PATH + suffix;
}

function buildRequestHeaders(incomingHeaders) {
  const headers = {};
  for (const name of Object.keys(incomingHeaders || {})) {
    const value = incomingHeaders[name];
    if (value === undefined) continue;
    const lower = name.toLowerCase();
    if (HOP_BY_HOP.has(lower)) continue;
    if (lower === 'host' || lower === 'accept-encoding') continue;
    if (lower === 'x-forwarded-proto' || lower === 'x-forwarded-host' || lower === 'forwarded') continue;
    headers[name] = value;
  }
  headers.Host = target.host;
  headers['X-Forwarded-Proto'] = 'https';
  headers['Accept-Encoding'] = 'identity';
  return headers;
}

function rewriteLocation(location) {
  try {
    const parsed = new URL(location, target.origin + '/');
    if (parsed.origin === target.origin) {
      return parsed.pathname + parsed.search + parsed.hash;
    }
  } catch (error) {
    // Mantém o valor original se não for uma URL válida.
  }
  return location;
}

function buildResponseHeaders(upstreamHeaders) {
  const headers = {};
  for (const name of Object.keys(upstreamHeaders || {})) {
    const value = upstreamHeaders[name];
    if (value === undefined) continue;
    const lower = name.toLowerCase();
    if (HOP_BY_HOP.has(lower)) continue;
    if (lower === 'strict-transport-security' || lower === 'alt-svc') continue;
    if (lower === 'content-security-policy' || lower === 'content-security-policy-report-only') continue;
    if (lower === 'location' && typeof value === 'string') {
      headers[name] = rewriteLocation(value);
      continue;
    }
    headers[name] = value;
  }
  return headers;
}

function logRequest(req, status, startedAt, extra) {
  const elapsed = Date.now() - startedAt;
  const suffix = extra ? ' (' + extra + ')' : '';
  console.log('[' + new Date().toISOString() + '] ' + req.method + ' ' + req.url + ' -> ' + status + ' ' + elapsed + 'ms' + suffix);
}

const server = http.createServer(function handleRequest(req, res) {
  const startedAt = Date.now();
  const transport = target.protocol === 'https:' ? https : http;

  let responded = false;
  let finished = false;

  const upstream = transport.request({
    protocol: target.protocol,
    hostname: target.hostname,
    port: target.port || (target.protocol === 'https:' ? 443 : 80),
    method: req.method,
    path: buildTargetPath(req.url),
    headers: buildRequestHeaders(req.headers)
  }, function handleUpstreamResponse(upstreamRes) {
    responded = true;
    const statusCode = upstreamRes.statusCode || 502;
    const responseHeaders = buildResponseHeaders(upstreamRes.headers);

    if (upstreamRes.statusMessage) {
      res.writeHead(statusCode, upstreamRes.statusMessage, responseHeaders);
    } else {
      res.writeHead(statusCode, responseHeaders);
    }
    upstreamRes.pipe(res);

    upstreamRes.on('end', function upstreamEnded() {
      finished = true;
      logRequest(req, statusCode, startedAt);
    });
    upstreamRes.on('error', function upstreamResponseError() {
      if (!res.writableEnded) res.destroy();
    });
  });

  function fail(statusCode, message, detail) {
    if (finished) return;
    finished = true;
    if (!responded && !res.headersSent) {
      const payload = JSON.stringify({ erro: message });
      res.writeHead(statusCode, {
        'Content-Type': 'application/json; charset=utf-8',
        'Content-Length': Buffer.byteLength(payload),
        'Cache-Control': 'no-store'
      });
      res.end(payload);
    } else if (!res.writableEnded) {
      res.destroy();
    }
    logRequest(req, statusCode, startedAt, detail || '');
  }

  upstream.setTimeout(UPSTREAM_TIMEOUT_MS, function upstreamTimedOut() {
    upstream.destroy(new Error('timeout'));
  });

  upstream.on('error', function upstreamError(error) {
    const timedOut = error && error.message === 'timeout';
    if (responded) {
      if (!res.writableEnded) res.destroy();
      if (!finished) {
        finished = true;
        logRequest(req, 502, startedAt, error && error.message);
      }
      return;
    }
    fail(
      timedOut ? 504 : 502,
      timedOut ? 'Tempo esgotado ao conectar ao servidor.' : 'A ponte nao conseguiu conectar ao servidor.',
      error && error.message
    );
  });

  req.on('aborted', function clientAborted() {
    upstream.destroy();
  });
  res.on('close', function clientClosed() {
    if (!res.writableEnded) upstream.destroy();
  });

  req.pipe(upstream);
});

server.on('error', function serverError(error) {
  if (error && error.code === 'EADDRINUSE') {
    console.error('A porta ' + PORT + ' ja esta em uso. Feche o outro processo ou use PORT=8081 node ponte-ipad.js');
  } else {
    console.error('Falha ao iniciar a ponte:', error && error.message ? error.message : error);
  }
  process.exit(1);
});

function localIPv4Addresses() {
  const addresses = [];
  const interfaces = os.networkInterfaces();
  for (const name of Object.keys(interfaces)) {
    const entries = interfaces[name] || [];
    for (const entry of entries) {
      const isIPv4 = entry.family === 'IPv4' || entry.family === 4;
      if (isIPv4 && !entry.internal) addresses.push(entry.address);
    }
  }
  return addresses;
}

server.listen(PORT, HOST, function serverListening() {
  const addresses = localIPv4Addresses();
  console.log('Ponte HTTP Luna IA (compativel com iOS 7)');
  console.log('Destino HTTPS: ' + target.origin + TARGET_BASE_PATH);
  console.log('Escutando em: http://' + HOST + ':' + PORT);
  if (addresses.length > 0) {
    console.log('No iPad, use: http://' + addresses[0] + ':' + PORT);
    for (let i = 1; i < addresses.length; i += 1) {
      console.log('Outro endereco local: http://' + addresses[i] + ':' + PORT);
    }
  } else {
    console.log('Nenhum IPv4 local encontrado; use http://SEU-IP-LOCAL:' + PORT);
  }
  console.log('No app Luna IA: a conexão é automática; para usar esta ponte local, toque na engrenagem (Configurar Servidor) e informe a URL acima (sem /chat).');
  console.log('Pressione Ctrl+C para parar.');
});
