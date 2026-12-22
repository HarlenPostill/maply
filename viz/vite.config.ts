import { execSync } from 'node:child_process';
import { createReadStream, statSync } from 'node:fs';
import path from 'node:path';
import { defineConfig, type Plugin } from 'vite';
import react from '@vitejs/plugin-react';

// The survey photos live in the main workspace's tagger/data, never in this repo.
const workspace = path.dirname(execSync('git rev-parse --path-format=absolute --git-common-dir', { cwd: __dirname }).toString().trim());
const job = path.join(workspace, 'tagger', 'data', 'jobs', 'city-of-sydney-divided-roads-fixed');

/** Serves /media/{images|thumbs}/<street>/<file>.jpg read-only from the survey job. */
function media(): Plugin {
  return {
    name: 'maply-media',
    configureServer(server) {
      server.middlewares.use('/media', (req, res, next) => {
        const url = decodeURIComponent((req.url ?? '').split('?')[0]);
        const match = /^\/(images|thumbs)\/([a-z0-9-]+)\/([A-Za-z0-9_.-]+\.jpg)$/.exec(url);
        if (!match) return next();
        const file = path.join(job, match[1], match[2], match[3]);
        if (!file.startsWith(job + path.sep)) return next();
        try {
          const stat = statSync(file);
          res.setHeader('Content-Type', 'image/jpeg');
          res.setHeader('Content-Length', stat.size);
          res.setHeader('Cache-Control', 'public, max-age=86400');
          createReadStream(file).pipe(res);
        } catch {
          res.statusCode = 404;
          res.end();
        }
      });
    },
  };
}

// MapLibre 6 loads its worker relative to its own module; pre-bundling breaks that path.
export default defineConfig({ plugins: [react(), media()], optimizeDeps: { exclude: ['maplibre-gl'] } });
