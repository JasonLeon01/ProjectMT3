// Run under the deployment user's systemd manager and the SSH wrapper's lock.
import { execFileSync } from 'node:child_process';
import { lstatSync, mkdirSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { get } from 'node:http';
import { createServer } from 'node:net';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';

if (Number(process.versions.node.split('.')[0]) < 24) throw new Error('Node.js 24+ is required.');
const project = 'ProjectMT3';
const service = 'projectmt3-server.service';
const home = process.cwd();
const stage = import.meta.dirname;
const directory = readFileSync(join(stage, 'destination'), 'utf8');
if (!/^[a-zA-Z0-9_][a-zA-Z0-9._-]*$/.test(directory)) throw new Error('Invalid deployment directory.');
const live = join(home, directory);
const incoming = join(stage, 'LudorkServer');
const previous = join(home, '.projectmt3-server.previous');
const unit = join(home, '.config/systemd/user', service);
const config = 'config/project.json';
const privateLua = 'projects/' + Buffer.from(project).toString('hex');
const marker = '# Managed by ProjectMT3 deployment';

function state(path) {
  return lstatSync(path, { throwIfNoEntry: false });
}

function systemctl(...args) {
  return execFileSync('systemctl', ['--user', ...args], { encoding: 'utf8', timeout: 45000 }).trim();
}

function property(name) {
  return systemctl('show', service, '--property=' + name, '--value');
}

function settings(root) {
  const path = join(root, config);
  if (!state(path)?.isFile() || realpathSync(path) !== path) throw new Error('Missing or linked project configuration.');
  const value = JSON.parse(readFileSync(path, 'utf8'));
  if (value.version !== 1 || value.project !== project) throw new Error('Expected a dedicated ProjectMT3 installation.');
  const { gamePort, managementPort } = value;
  if (![gamePort, managementPort].every(p => Number.isInteger(p) && p > 0 && p <= 65535)
      || gamePort === managementPort) throw new Error('Invalid game or management port.');
  return { gamePort, managementPort };
}

function checkPort(port, setting) {
  return new Promise((resolve, reject) => {
    const probe = createServer(socket => socket.destroy());
    probe.once('error', error => reject(new Error(setting + ' cannot listen: ' + error.code)));
    probe.listen(port, '0.0.0.0', () => probe.close(resolve));
  });
}

function ownsBackend() {
  const lock = join(live, 'data/.server.lock');
  if (!state(lock)?.isFile()) return false;
  const { pid } = JSON.parse(readFileSync(lock, 'utf8'));
  if (!Number.isSafeInteger(pid) || pid < 2 || !state('/proc/' + pid)) return false;
  const command = readFileSync('/proc/' + pid + '/cmdline', 'utf8').split('\0');
  const parent = readFileSync('/proc/' + pid + '/status', 'utf8').match(/^PPid:\s+(\d+)$/m)?.[1];
  return command[1] === join(live, 'backend/main.js') && parent === property('MainPID');
}

// Use HTTP directly. Node fetch rejects Ludork's default game port (6666).
function request(port, path) {
  return new Promise((resolve, reject) => {
    const req = get({ hostname: '127.0.0.1', port, path, signal: AbortSignal.timeout(2000) }, response => {
      let body = '';
      response.setEncoding('utf8');
      response.on('data', chunk => { body += chunk; });
      response.on('error', reject);
      response.on('end', () => {
        if (response.statusCode !== 200) return reject(new Error('Unexpected HTTP status ' + response.statusCode));
        resolve(body);
      });
    });
    req.on('error', reject);
  });
}

async function health(port) {
  const value = JSON.parse(await request(port, '/api/v1/health'));
  if (value.service !== 'LudorkServer' || value.project !== project) throw new Error('Unexpected service identity.');
}

async function start() {
  const { gamePort, managementPort } = settings(live);
  if (property('ActiveState') === 'failed') systemctl('reset-failed', service);
  systemctl('start', service);
  const deadline = Date.now() + 35000;
  let reason = 'service did not start';
  while (Date.now() < deadline) {
    await sleep(350);
    if (property('ActiveState') !== 'active') break;
    try {
      await health(gamePort);
      await request(managementPort, '/');
      await health(managementPort);
      if (ownsBackend()) return;
      reason = 'backend ownership mismatch';
    } catch (error) {
      reason = error.message;
    }
  }
  throw new Error('Server startup failed: ' + reason + '. See journalctl --user -u ' + service);
}

const unitText = [
  marker, '[Unit]', 'Description=ProjectMT3 Ludork Server', '',
  '[Service]', 'Type=simple', 'WorkingDirectory=%h/' + directory,
  'Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin',
  'ExecStart=/usr/bin/env node tools/start.mjs', 'Restart=on-failure',
  'RestartSec=5', 'KillMode=mixed', 'TimeoutStopSec=30', 'UMask=0077', '',
  '[Install]', 'WantedBy=default.target', '',
].join('\n');

const existing = state(live);
if (existing && !existing.isDirectory()) throw new Error('Expected a real deployment directory.');
if (state(previous)) throw new Error('Unfinished deployment. Check the previous installation before retrying.');
const data = state(join(live, 'data'));
if (data && !data.isDirectory()) throw new Error('Invalid or linked data directory.');
// A failed first start may have created only this project's empty data store.
if (data && readdirSync(join(live, 'data')).some(name =>
  name !== '.server.lock' && name !== Buffer.from(project).toString('hex'))) {
  throw new Error('The data directory contains another project.');
}
const current = existing && readdirSync(live).some(name => name !== 'data') ? settings(live) : null;
const installed = state(unit);
if (installed && (!installed.isFile() || !current ||
    !readFileSync(unit, 'utf8').startsWith(marker + '\n') || property('WorkingDirectory') !== live)) {
  throw new Error('The existing systemd unit does not belong to this deployment.');
}
if (!installed && property('LoadState') !== 'not-found') throw new Error('Unexpected existing systemd unit.');
const running = installed && property('ActiveState') === 'active';
if (running && !ownsBackend()) throw new Error('The running service does not own the deployment lock.');
if (!running && state(join(live, 'data/.server.lock'))) throw new Error('Unmanaged or stale deployment lock.');

execFileSync('tar', ['-xzf', join(stage, 'server.tar.gz'), '-C', stage]);
const next = settings(incoming);
if (state(join(incoming, 'data'))) throw new Error('Server archives cannot include live data.');
for (const path of ['tools/start.mjs', 'backend/main.js', 'backend/management.js', 'frontend/index.html',
  'lua/Framework/Net.lua', 'lua/Common/Enums/NetRpc.lua', privateLua + '/Main.lua',
  privateLua + '/Guest.lua', privateLua + '/MapMessages.lua']) {
  if (!state(join(incoming, path))?.isFile()) throw new Error('Incomplete ProjectMT3 server archive.');
}
execFileSync('npm', ['ci', '--omit=dev', '--no-audit', '--no-fund'], { cwd: incoming, stdio: 'inherit' });
const owned = running ? [current.gamePort, current.managementPort] : [];
if (!owned.includes(next.gamePort)) await checkPort(next.gamePort, 'LUDORK_SERVER_PORT');
if (!owned.includes(next.managementPort)) await checkPort(next.managementPort, 'LUDORK_SERVER_MANAGEMENT_PORT');

mkdirSync(join(home, '.config/systemd/user'), { recursive: true });
if (!existing) mkdirSync(live, { mode: 0o700 });
mkdirSync(previous, { mode: 0o700 });
const replaced = [];
let started = false;
let createdUnit = false;
try {
  if (installed) systemctl('stop', service);
  if (state(join(live, 'data/.server.lock'))) throw new Error('Server did not release the data lock.');
  for (const name of readdirSync(live)) {
    if (name !== 'data') renameSync(join(live, name), join(previous, name));
  }
  for (const name of readdirSync(incoming)) {
    renameSync(join(incoming, name), join(live, name));
    replaced.push(name);
  }
  if (!installed) {
    writeFileSync(unit, unitText, { flag: 'wx', mode: 0o600 });
    createdUnit = true;
    systemctl('daemon-reload');
  }
  systemctl('enable', service);
  started = true;
  await start();
} catch (error) {
  console.error('Deployment failed. Restoring the previous installation.');
  if (started) systemctl('stop', service);
  if (createdUnit) {
    systemctl('disable', service);
    rmSync(unit);
    systemctl('daemon-reload');
  }
  for (const name of replaced) renameSync(join(live, name), join(incoming, name));
  for (const name of readdirSync(previous)) renameSync(join(previous, name), join(live, name));
  if (running) await start();
  rmSync(previous, { recursive: true });
  throw error;
}
rmSync(previous, { recursive: true });
console.log('ProjectMT3 is running. Game, management UI and proxy checks passed.');
