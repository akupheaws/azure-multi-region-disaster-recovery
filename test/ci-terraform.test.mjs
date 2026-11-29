import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const source = path => fileURLToPath(new URL('../' + path, import.meta.url));
const tf = [
  '#!/usr/bin/env node',
  "const fs = require('node:fs');",
  'const args = process.argv.slice(2);',
  'const command = args[1];',
  "if (command === 'plan') {",
  "  fs.writeFileSync(args.find(arg => arg.startsWith('-out=')).slice(5), 'saved-plan-bytes');",
  "  process.exit(Number(process.env.FAKE_PLAN_STATUS || '2'));",
  '}',
  "if (command === 'show' && args.length === 3) {",
  "  console.log(process.env.FAKE_TF_STATE || '{}');",
  '  process.exit(0);',
  '}',
  "if (command === 'show') {",
  "  const type = process.env.FAKE_GROUP_DELETION ? 'azurerm_resource_group' : 'azurerm_linux_web_app';",
  "  const actions = process.env.FAKE_GROUP_DELETION ? ['delete'] : ['create'];",
  "  console.log(JSON.stringify({resource_changes: [{type, mode: 'managed', address: type + '.lab', change: {actions, after: {private: 'never-print-me'}}}]}));",
  '}',
  "if (command === 'apply') fs.writeFileSync(process.env.FAKE_APPLIED, fs.readFileSync(args.at(-1)));",
].join('\n');
const az = [
  '#!/usr/bin/env node',
  "const fs = require('node:fs');",
  'const args = process.argv.slice(2);',
  "if (args.slice(0, 3).join(' ') === 'sql server list') {",
  "  console.log(process.env.FAKE_SQL_SERVERS || '[]');",
  '  process.exit(0);',
  '}',
  "if (args.slice(0, 3).join(' ') === 'sql failover-group list') {",
  "  console.log(process.env.FAKE_SQL_GROUPS || '[]');",
  '  process.exit(0);',
  '}',
  "if (args[0] !== 'storage' || args[1] !== 'blob') process.exit(2);",
  "if (args[args.indexOf('--auth-mode') + 1] !== 'login') process.exit(3);",
  "if (args[args.indexOf('--container-name') + 1] !== 'tfplans') process.exit(4);",
  "const file = args[args.indexOf('--file') + 1];",
  "if (args[2] === 'upload') fs.copyFileSync(file, process.env.FAKE_REMOTE);",
  "else if (args[2] === 'download') fs.copyFileSync(process.env.FAKE_REMOTE, file);",
  'else process.exit(5);',
].join('\n');

function fixture(context) {
  const dir = mkdtempSync(join(tmpdir(), 'northline-ci-test-'));
  context.after(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, 'bin'));
  mkdirSync(join(dir, 'scripts'));
  mkdirSync(join(dir, 'infra', 'ci'), { recursive: true });
  for (const [name, contents] of [['terraform', tf], ['az', az]]) {
    const path = join(dir, 'bin', name);
    writeFileSync(path, contents);
    chmodSync(path, 0o755);
  }
  copyFileSync(source('scripts/ci-terraform.sh'), join(dir, 'scripts', 'ci-terraform.sh'));
  copyFileSync(source('infra/ci/backend.tf.example'), join(dir, 'infra', 'ci', 'backend.tf.example'));
  const env = {
    ...process.env,
    PATH: join(dir, 'bin') + ':' + process.env.PATH,
    RUNNER_TEMP: dir,
    AZURE_STATE_ACCOUNT: 'northlineteststate',
    TF_VAR_prefix: 'northlinetest',
    ARM_SUBSCRIPTION_ID: '11111111-1111-4111-8111-111111111111',
    GITHUB_RUN_ID: '100',
    GITHUB_RUN_ATTEMPT: '2',
    GITHUB_SHA: 'fixture',
    GITHUB_OUTPUT: join(dir, 'outputs'),
    GITHUB_STEP_SUMMARY: join(dir, 'summary'),
    FAKE_APPLIED: join(dir, 'applied'),
    FAKE_REMOTE: join(dir, 'remote-plan'),
  };
  const run = (args, overrides = {}) => spawnSync('bash', [join(dir, 'scripts', 'ci-terraform.sh'), ...args], {
    env: { ...env, ...overrides },
    encoding: 'utf8',
  });
  return { env, run, dir };
}

test('keeps plan contents private and accepts only the exact reviewed bytes', context => {
  const { env, run } = fixture(context);
  const result = run(['plan', 'provision', 'true']);
  assert.equal(result.status, 0, result.stderr);
  const summary = readFileSync(env.GITHUB_STEP_SUMMARY, 'utf8');
  assert.match(summary, /azurerm_linux_web_app\.lab/);
  assert.doesNotMatch(summary, /never-print-me|saved-plan-bytes/);
  const output = Object.fromEntries(readFileSync(env.GITHUB_OUTPUT, 'utf8').trim().split('\n').map(line => line.split('=')));
  assert.equal(output.has_changes, 'true');
  assert.equal(output.blob, 'northlinetest/100/2/provision.tfplan');
  const inputs = ['apply', 'provision', output.blob, output.sha256];
  const exact = run(inputs, { GITHUB_RUN_ATTEMPT: '3' });
  assert.equal(exact.status, 0, exact.stderr);
  assert.equal(readFileSync(env.FAKE_APPLIED, 'utf8'), 'saved-plan-bytes');

  rmSync(env.FAKE_APPLIED);
  writeFileSync(env.FAKE_REMOTE, 'different-plan');
  const tampered = run(inputs);
  assert.equal(tampered.status, 1);
  assert.match(tampered.stderr, /checksum/);
  assert.equal(existsSync(env.FAKE_APPLIED), false);
  assert.notEqual(run(['apply', 'provision', 'otherlab/100/2/provision.tfplan', output.sha256]).status, 0);
});

test('a no-op plan does not publish anything', context => {
  const { env, run } = fixture(context);
  const result = run(['plan', 'provision', 'false'], { FAKE_PLAN_STATUS: '0' });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(existsSync(env.FAKE_REMOTE), false);
  assert.match(readFileSync(env.GITHUB_OUTPUT, 'utf8'), /^has_changes=false/);
});

test('protects standalone state and excludes resource groups from teardown', context => {
  const { dir, env, run } = fixture(context);
  assert.equal(run(['plan', 'decommission'], { CONFIRM_LAB_REMOVAL: 'false' }).status, 2);
  const teardown = run(['plan', 'decommission'], { CONFIRM_LAB_REMOVAL: 'true', FAKE_GROUP_DELETION: '1' });
  assert.match(teardown.stderr, /still manages resource groups/);
  assert.equal(teardown.status, 1);
  assert.equal(existsSync(env.FAKE_REMOTE), false);
  writeFileSync(join(dir, 'infra', 'terraform.tfstate'), '{}');
  const standalone = run(['init']);
  assert.equal(standalone.status, 1, standalone.stderr);
  assert.match(standalone.stderr, /contains standalone Terraform state/);
});

test('checks the SQL writer from state without outputs and permits an interrupted teardown to resume', context => {
  const { env, run } = fixture(context);
  const inputs = {
    CONFIRM_LAB_REMOVAL: 'true',
    FAKE_TF_STATE: JSON.stringify({ values: { root_module: { resources: [{
      address: 'azurerm_mssql_failover_group.checkout',
      values: {
        name: 'lab-group',
        server_id: `/subscriptions/${env.ARM_SUBSCRIPTION_ID}/resourceGroups/lab-eastus2/providers/Microsoft.Sql/servers/lab-sql`,
      },
    }] } } }),
    FAKE_SQL_SERVERS: JSON.stringify([{ name: 'lab-sql' }]),
    FAKE_SQL_GROUPS: JSON.stringify([{ name: 'lab-group', replicationRole: 'Primary' }]),
  };
  const plan = run(['plan', 'decommission'], inputs);
  assert.equal(plan.status, 0, plan.stderr);
  const output = Object.fromEntries(readFileSync(env.GITHUB_OUTPUT, 'utf8').trim().split('\n').map(line => line.split('=')));
  const apply = ['apply', 'decommission', output.blob, output.sha256];
  const switched = run(apply, { ...inputs, FAKE_SQL_GROUPS: JSON.stringify([{ name: 'lab-group', replicationRole: 'Secondary' }]) });
  assert.equal(switched.status, 1, switched.stderr);
  assert.match(switched.stderr, /Restore the original SQL writer/);
  assert.equal(existsSync(env.FAKE_APPLIED), false);
  const resumed = run(apply, { ...inputs, FAKE_SQL_GROUPS: '[]' });
  assert.equal(resumed.status, 0, resumed.stderr);
  assert.equal(existsSync(env.FAKE_APPLIED), true);
});
