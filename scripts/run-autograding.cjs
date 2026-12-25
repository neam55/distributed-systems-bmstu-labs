// Run the unmodified education/autograding@v1 bundle with an isolated HOME.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawn } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const grader = path.join(root, '.runtime/grader/dist/index.js');
if (!fs.existsSync(grader)) {
  throw new Error('Clone education/autograding@v1 into .runtime/grader first (see README.md)');
}
if (!process.env.BASE_URL) throw new Error('Set BASE_URL to the Gateway Ingress URL');

const home = fs.mkdtempSync(path.join(os.tmpdir(), 'lab04-'));
process.on('exit', () => fs.rmSync(home, { recursive: true, force: true }));
const kube = path.join(home, '.kube');
fs.mkdirSync(kube, { mode: 0o700 });
const config = execFileSync('kubectl', ['config', 'view', '--minify', '--flatten', '--raw']);
fs.writeFileSync(path.join(kube, 'config'), config, { mode: 0o600 });
fs.writeFileSync(path.join(kube, 'lab04-url'), process.env.BASE_URL);

const child = spawn(process.execPath, [grader], {
  cwd: root,
  env: { ...process.env, GITHUB_WORKSPACE: root, HOME: home, GITHUB_TOKEN: '', INPUT_TOKEN: '' },
  stdio: ['ignore', 'pipe', 'inherit'],
});
let output = '';
child.stdout.setEncoding('utf8');
child.stdout.on('data', chunk => {
  output += chunk;
  process.stdout.write(chunk);
});
child.on('close', code => {
  if (code !== 0 || !output.includes('All tests passed') ||
      !output.includes('🦄') || !output.includes('Points 10/10')) {
    console.error('Classroom did not confirm a complete 10/10 pass with unicorns.');
    process.exitCode = 1;
  }
});
