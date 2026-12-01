// Development tool: runs the worker bundle many times in headless Chrome and
// records the memory of every Chrome process by type, to tell a leak in the
// pipeline from memory the browser frees on its own schedule.
//
// Windows only (it reads process memory through PowerShell). Needs Node 22+,
// Chrome, the fixtures and the fixture server:
//
//   python tool/fixture_server.py                 (own terminal)
//   node tool/web_soak.mjs [--jobs 40] [--fixture h264_720p_no_audio.mp4] [--chrome <path>]
//
// For each batch it prints one line: jobs done, then megabytes of working set
// for the browser process, the GPU process, the renderers, the utility
// processes, and the total. At the end it asks the page for a garbage
// collection (DevTools protocol) and prints the numbers again.

import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const args = process.argv.slice(2);
const option = (name, fallback) => {
  const index = args.indexOf(`--${name}`);
  return index >= 0 ? args[index + 1] : fallback;
};
const jobs = Number(option('jobs', '40'));
const fixture = option('fixture', 'h264_720p_no_audio.mp4');
const server = option('server', 'http://127.0.0.1:8765');
const chromePath = option('chrome', 'C:/Program Files/Google/Chrome/Application/chrome.exe');
const root = dirname(dirname(fileURLToPath(import.meta.url)));
const workerSource = readFileSync(join(root, 'packages/video_normalizer_web/assets/video_normalizer_worker.js'), 'utf8');

const profile = mkdtempSync(join(tmpdir(), 'vn-soak-'));
const marker = profile.split(/[\\/]/).pop();
const port = 9300 + Math.floor(Math.random() * 500);
const chrome = spawn(
  chromePath,
  [`--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check',
    '--disable-extensions', '--headless=new', 'about:blank'],
  { stdio: 'ignore' },
);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function memory() {
  const script =
    `Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -match '${marker}' } | ` +
    `ForEach-Object { $t = if ($_.CommandLine -match '--type=([a-z-]+)') { $Matches[1] } else { 'browser' }; "$t $([int]($_.WorkingSetSize / 1MB))" }`;
  const out = execFileSync('powershell', ['-NoProfile', '-Command', script], { encoding: 'utf8' });
  const totals = { browser: 0, 'gpu-process': 0, renderer: 0, utility: 0, other: 0 };
  for (const line of out.split(/\r?\n/)) {
    const [type, megabytes] = line.trim().split(' ');
    if (!megabytes) continue;
    if (type in totals) totals[type] += Number(megabytes);
    else if (type !== 'crashpad-handler') totals.other += Number(megabytes);
  }
  const total = Object.values(totals).reduce((a, b) => a + b, 0);
  return `browser ${totals.browser}  gpu ${totals['gpu-process']}  renderers ${totals.renderer}  utility ${totals.utility}  total ${total}`;
}

let exitCode = 0;
try {
  let socketUrl = null;
  for (let i = 0; i < 100 && !socketUrl; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
      socketUrl = list.find((t) => t.type === 'page')?.webSocketDebuggerUrl ?? null;
    } catch {
      await sleep(200);
    }
  }
  if (!socketUrl) throw new Error('Chrome did not open a debugging port');
  const ws = new WebSocket(socketUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  let nextId = 1;
  const pending = new Map();
  ws.addEventListener('message', (event) => {
    const message = JSON.parse(event.data);
    const waiter = pending.get(message.id);
    if (!waiter) return;
    pending.delete(message.id);
    if (message.error) waiter.reject(new Error(JSON.stringify(message.error)));
    else waiter.resolve(message.result);
  });
  const send = (method, params = {}) =>
    new Promise((resolve, reject) => {
      const id = nextId++;
      pending.set(id, { resolve, reject });
      ws.send(JSON.stringify({ id, method, params }));
    });
  const evaluate = async (expression) => {
    const result = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
    return result.result.value;
  };

  await send('Page.enable');
  await send('Page.navigate', { url: `${server}/health` });
  await sleep(1500);
  await evaluate(`(async () => {
    const url = URL.createObjectURL(new Blob([${JSON.stringify(workerSource)}], { type: 'text/javascript' }));
    const source = await (await fetch('/fixtures/${fixture}')).blob();
    const settings = { width: 1280, height: 720, videoBitrate: 2500000, profile: 'main', level: 31, keyframeIntervalSeconds: 2,
      frameRateMode: 'keep', decimationFactor: 1, frameRateCap: null, expectedFrameRate: 30, sourceIsHdr: false, hdrFallback: 'fail' };
    window.__job = () => new Promise((resolve, reject) => {
      const worker = new Worker(url);
      worker.onerror = (e) => { worker.terminate(); reject(new Error(e.message)); };
      worker.onmessage = (event) => {
        const m = event.data;
        if (m.type === 'ready' || m.type === 'progress') return;
        worker.terminate();
        if (m.type !== 'done') { reject(new Error(m.code + ': ' + m.message)); return; }
        // The output Blob is dropped here, as an app does after its upload.
        resolve({ size: m.blob.size, open: m.statistics.openVideoFrames + m.statistics.openAudioSamples, frames: m.statistics.videoFramesEncoded });
      };
      worker.postMessage({ type: 'run', blob: source, action: 'transcode', settings, audio: { mode: 'none', sampleRate: null, channels: null, bitrate: null }, stripLocationMetadata: true });
    });
    return source.size;
  })()`);

  console.log(`${jobs} transcodes of ${fixture}; megabytes of working set per Chrome process type`);
  console.log(`after   0 jobs: ${memory()}`);
  let open = 0;
  for (let i = 1; i <= jobs; i++) {
    const result = await evaluate('window.__job()');
    open += result.open;
    if (i % 5 === 0 || i === jobs) console.log(`after ${String(i).padStart(3)} jobs: ${memory()}`);
  }
  console.log(`frames or samples left open over all jobs: ${open}`);
  await send('HeapProfiler.collectGarbage');
  await sleep(4000);
  console.log(`after a garbage collection: ${memory()}`);
  await sleep(10000);
  console.log(`ten seconds later:          ${memory()}`);
  await Promise.race([send('Browser.close'), sleep(3000)]).catch(() => undefined);
} catch (error) {
  console.error(String(error?.stack ?? error));
  exitCode = 1;
} finally {
  await sleep(500);
  try {
    chrome.kill();
  } catch {
    // already gone
  }
  await sleep(500);
  try {
    rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
  } catch {
    // leftovers in the temp folder are harmless
  }
  process.exit(exitCode);
}
