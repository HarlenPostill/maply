// How a script talks to OpenPencil without leaving it in a mess:
// - `holdLock(label)`: one writer at a time. Parallel builders crash OpenPencil, so a second one is
//   refused with who holds it. Child processes of the holder (save.mjs, mcp.mjs) are let through.
// - `closeBridge(p)`: end the MCP bridge cleanly. A killed bridge can stay listed in OpenPencil as an
//   idle agent; dozens of them pile up over a long build.
import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';

const LOCK = resolve('design/.openpencil.lock');

const alive = pid => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

/** Who holds the lock, if a live process other than us or our parent holder does. */
export function lockHolder() {
  if (!existsSync(LOCK)) return null;
  const held = JSON.parse(readFileSync(LOCK, 'utf8'));
  const ours = held.pid === process.pid || String(held.pid) === process.env.OP_LOCK_PID;
  return !ours && alive(held.pid) ? held : null;
}

export function holdLock(label) {
  const held = lockHolder();
  if (held) {
    console.error(
      `OpenPencil is in use by ${held.label} (pid ${held.pid}, since ${held.started}). ` +
        'Wait for it to finish; delete design/.openpencil.lock only if that process is gone.'
    );
    process.exit(2);
  }
  if (process.env.OP_LOCK_PID) return; // our parent holds it
  writeFileSync(LOCK, JSON.stringify({ pid: process.pid, label, started: new Date().toISOString() }));
  process.env.OP_LOCK_PID = String(process.pid);
  const release = () => {
    if (existsSync(LOCK) && JSON.parse(readFileSync(LOCK, 'utf8')).pid === process.pid) rmSync(LOCK);
  };
  process.on('exit', release);
  for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => process.exit(130));
}

/** Ends the bridge: close its input so it disconnects, and kill it only if it hangs. */
export function closeBridge(p) {
  return new Promise(done => {
    if (p.exitCode !== null) return done();
    const timer = setTimeout(() => {
      p.kill();
      done();
    }, 3000);
    p.once('exit', () => {
      clearTimeout(timer);
      done();
    });
    p.stdin.end();
  });
}
