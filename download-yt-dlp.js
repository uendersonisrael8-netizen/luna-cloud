#!/usr/bin/env node
/**
 * Script para baixar yt-dlp automaticamente se não estiver instalado.
 * Usado pelo postinstall ou pela inicialização do servidor.
 */

const { exec } = require('child_process');
const fs = require('fs');
const https = require('https');
const http = require('http');
const path = require('path');

const YTDLP_PATH = process.env.YTDLP_PATH || '/tmp/yt-dlp';
const YTDLP_DOWNLOAD_URL = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp';

function baixarYtDlp() {
  return new Promise((resolve, reject) => {
    // Verifica se já existe
    fs.access(YTDLP_PATH, fs.constants.X_OK, (err) => {
      if (!err) {
        console.log('[Luna] yt-dlp já está disponível em ' + YTDLP_PATH);
        return resolve(true);
      }

      console.log('[Luna] Baixando yt-dlp para ' + YTDLP_PATH + '...');

      // Usa curl para download (mais confiável em servidores)
      exec('curl -L ' + YTDLP_DOWNLOAD_URL + ' -o ' + YTDLP_PATH + ' && chmod a+rx ' + YTDLP_PATH,
        { timeout: 60000 },
        (downloadErr) => {
          if (downloadErr) {
            console.error('[Luna] Falha ao baixar yt-dlp:', downloadErr.message);
            return resolve(false);
          }
          console.log('[Luna] yt-dlp baixado com sucesso para ' + YTDLP_PATH);
          resolve(true);
        }
      );
    });
  });
}

// Executa se chamado diretamente
if (require.main === module) {
  baixarYtDlp().then((success) => {
    if (success) {
      console.log('[Luna] yt-dlp pronto para uso.');
      process.exit(0);
    } else {
      console.log('[Luna] Aviso: yt-dlp não disponível. Busca de vídeos desativada.');
      process.exit(0);
    }
  });
}

module.exports = { baixarYtDlp, YTDLP_PATH };