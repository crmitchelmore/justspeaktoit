import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { digest } from '../release-train-lib.mjs';

const cli = fileURLToPath(new URL('../ios/owner-testflight.mjs', import.meta.url));
const repo = 'crmitchelmore/justspeaktoit';
const source = 'a'.repeat(40);
const newer = 'b'.repeat(40);
const tagObject = 'c'.repeat(40);
const pin = 'owner-auto.' + 'd'.repeat(64);
const tag = 'alpha-build-42';
const checkStep = "Read Apple's iOS Alpha version floor";
const allocateStep = 'Allocate the iOS-only update from green main CI';
const deliver = ['deliver', '--source', source, '--check-run', '123', '--version', '3.5.1', '--fingerprint', pin];

const ci = {
    head_sha: source, head_repository: { full_name: repo }, head_branch: 'main', event: 'push',
    run_number: 4, status: 'completed', conclusion: 'success',
};
const checkedRun = {
    ...ci, path: '.github/workflows/alpha-release.yml', event: 'workflow_dispatch', run_attempt: 2,
};
const checkedJob = {
    id: 456, name: 'allocate-ios-update', conclusion: 'success',
    steps: [{ name: checkStep, conclusion: 'success' }, { name: allocateStep, conclusion: 'skipped' }],
};
const log = [
    '2026-12-12T11:59:59Z \u001b[36;1mChecking Apple\u001b[0m',
    `2026-12-12T12:00:00.123Z Verified automatic owner audience: ${pin}`,
    '2026-12-12T12:00:01Z Highest observed iOS Alpha marketing version: 3.5.0',
    '2026-12-12T12:00:01Z First higher patch: 3.5.1',
].join('\n');
const surface = {
    version: '3.5.1', baseline: newer, notes: 'Test notes', notesHash: digest('Test notes'),
    storeNotes: 'Store notes', storeNotesHash: digest('Store notes'),
};
const manifest = {
    schema: 1, train: 'alpha', tag, source, ordinal: 42, build: '202612121200',
    alphaIOSOnly: true, internalAudiencePin: pin, dependenciesHash: digest('lock'),
    surfaces: { ios: { ...surface, build: '1000.0.42' }, 'mac-direct': { ...surface, build: '202612121200' } },
};
const receipt = {
    status: 'verified', source, build: manifest.surfaces.ios.build, notesHash: surface.notesHash,
    appleBuildID: 'some-apple-build-id', distribution: 'internal_only', audiencePin: pin,
    checkedAt: '2026-12-12T12:00:00Z',
};

function fixture(t) {
    const cwd = mkdtempSync(join(tmpdir(), 'owner-testflight-test-'));
    t.after(() => rmSync(cwd, { recursive: true, force: true }));
    const responses = join(cwd, 'responses.json');
    const calls = join(cwd, 'calls.jsonl');
    writeFileSync(join(cwd, 'gh'), `#!/usr/bin/env node
const fs = require('node:fs');
const args = process.argv.slice(2);
const callLog = fs.readFileSync('calls.jsonl', 'utf8').trim().split('\\n').filter(Boolean).map(JSON.parse);
fs.appendFileSync('calls.jsonl', JSON.stringify(args) + '\\n');
const key = args[0] === 'api' && args[1] === '--hostname' && args[2] === 'github.com'
    ? args[3].replace('repos/${repo}/', '')
    : args[0] === 'release' && args[1] === 'download' ? args[6] : args.slice(0, 2).join(' ');
const rows = JSON.parse(fs.readFileSync('responses.json', 'utf8'));
if (!Object.hasOwn(rows, key)) {
    console.error('Unexpected gh call ' + JSON.stringify(args));
    process.exit(90);
}
const value = rows[key];
if (key.endsWith('/logs') && value.includes('\\x1b') && !args.includes('--allow-escape-sequences')) {
    console.error('the response contains terminal escape sequences');
    process.exit(1);
}
const result = key === 'git/ref/heads/main' ? value[callLog.filter(row => row[3] === args[3]).length] : value;
console.log(typeof result === 'string' ? result : JSON.stringify(result));
`, { mode: 0o755 });
    return (args, overrides = {}) => {
        writeFileSync(calls, '');
        writeFileSync(responses, JSON.stringify({
            'git/ref/heads/main': Array(3).fill({ object: { sha: source } }),
            [`git/commits/${source}`]: { sha: source, message: 'Fixture\n\nJSTI-Alpha-Scope: ios-only\n' },
            [`actions/workflows/ci.yml/runs?head_sha=${source}&event=push&branch=main&per_page=100`]: { workflow_runs: [ci] },
            'actions/runs/123': checkedRun,
            'actions/runs/123/attempts/2/jobs?per_page=100': { jobs: [checkedJob] },
            'actions/jobs/456/logs': log,
            'workflow run': 'https://github.com/example/run/789',
            [`git/ref/tags/${tag}`]: { object: { type: 'tag', sha: tagObject } },
            [`git/tags/${tagObject}`]: { tag, object: { type: 'commit', sha: source }, message: JSON.stringify(manifest) },
            'release-manifest.json': manifest,
            'ios-receipt.json': receipt,
            ...overrides,
        }));
        const result = spawnSync(process.execPath, [cli, ...args], {
            cwd, encoding: 'utf8', env: { ...process.env, PATH: `${cwd}:${process.env.PATH}` },
        });
        const dispatched = readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean).map(JSON.parse)
            .filter(call => call[0] === 'workflow');
        return { ...result, dispatched };
    };
}

const command = (...fields) => ['workflow', 'run', 'alpha-release.yml', '--repo', `github.com/${repo}`, '--ref', 'main',
    ...fields.flatMap(field => ['--raw-field', field])];

test('checks default to preview and explicit dispatch sends only read-only inputs', t => {
    const run = fixture(t);
    const preview = run([]);
    assert.equal(preview.status, 0, preview.stderr);
    assert.match(preview.stdout, /Preview/);
    assert.deepEqual(preview.dispatched, []);
    const request = run(['check', '--dispatch'], {
        [`git/commits/${source}`]: {
            sha: source, message: 'Fixture\n\nJSTI-Alpha-Scope: ios-only\n\nCo-authored-by: Author <author@example.test>',
        },
    });
    assert.equal(request.status, 0, request.stderr);
    assert.deepEqual(request.dispatched, [command('ios_mode=owner-check', `source=${source}`)]);
    assert.match(request.stdout, /fingerprint and version floor/);
});

test('only explicit delivery with matching approvals dispatches owner-auto on main', t => {
    const run = fixture(t);
    const preview = run(deliver);
    assert.equal(preview.status, 0, preview.stderr);
    assert.ok(!preview.stdout.includes('\x1b'));
    assert.deepEqual(preview.dispatched, []);
    const request = run([...deliver, '--dispatch']);
    assert.equal(request.status, 0, request.stderr);
    assert.deepEqual(request.dispatched, [command('ios_mode=owner-auto', `source=${source}`,
        'ios_version=3.5.1', `internal_audience_pin=${pin}`)]);
    assert.doesNotMatch(request.stdout, /delivered|status: verified/);
    for (const args of [deliver.slice(0, -2), [...deliver, '--source', source], [...deliver, '--dispatch=false']]) {
        const invalid = run([...args, '--dispatch']);
        assert.equal(invalid.status, 1);
        assert.deepEqual(invalid.dispatched, []);
    }
});

test('delivery refuses stale main, missing or ambiguous scope, and non-green latest main CI', t => {
    const run = fixture(t);
    const main = sha => ({ object: { sha } });
    const selected = `git/commits/${source}`;
    const ciPath = `actions/workflows/ci.yml/runs?head_sha=${source}&event=push&branch=main&per_page=100`;
    for (const [override, error] of [
        [{ 'git/ref/heads/main': [main(newer)] }, /current GitHub main/],
        [{ 'git/ref/heads/main': [main(source), main(newer)] }, /current GitHub main/],
        [{ [selected]: { sha: source, message: 'JSTI-Alpha-Scope: ios-only\n\nBody' } }, /commit trailer/],
        [{ [selected]: { sha: source, message: 'Title\n\nJSTI-Alpha-Scope: ios-only\nJSTI-Alpha-Scope: ios-only' } }, /commit trailer/],
        [{ [ciPath]: { workflow_runs: [ci, { ...ci, run_number: 5, status: 'in_progress' }] } }, /must be green/],
        [{ [ciPath]: { workflow_runs: [{ ...ci, head_branch: 'feature' }] } }, /must be green/],
    ]) {
        const result = run([...deliver, '--dispatch'], override);
        assert.equal(result.status, 1, result.stdout);
        assert.match(result.stderr, error);
        assert.deepEqual(result.dispatched, []);
    }
});

test('delivery binds the check to this release workflow, source, audience and version floor', t => {
    const run = fixture(t);
    for (const [override, error] of [
        [{ 'actions/runs/123': { ...checkedRun, head_sha: newer } }, /successful Alpha owner-check/],
        [{ 'actions/runs/123': { ...checkedRun, path: '.github/workflows/other.yml' } }, /successful Alpha owner-check/],
        [{ 'actions/runs/123': { ...checkedRun, conclusion: 'failure' } }, /successful Alpha owner-check/],
        [{ 'actions/runs/123/attempts/2/jobs?per_page=100': { jobs: [{ ...checkedJob, steps: [
            checkedJob.steps[0], { name: allocateStep, conclusion: 'success' },
        ] }] } }, /read-only owner-check/],
        [{ 'actions/jobs/456/logs': log.replace(pin, 'owner-auto.' + 'e'.repeat(64)) }, /approved fingerprint/],
        [{ 'actions/jobs/456/logs': log + '\n' + log }, /approved fingerprint/],
        [{ 'actions/jobs/456/logs': log.replace('3.5.0', '3.5.1') }, /must exceed/],
        [{ 'actions/jobs/456/logs': log.replace('3.5.0', '3.10.0') }, /must exceed/],
    ]) {
        const result = run([...deliver, '--dispatch'], override);
        assert.equal(result.status, 1, result.stdout);
        assert.match(result.stderr, error);
        assert.deepEqual(result.dispatched, []);
    }
});

test('receipt distinguishes verified evidence from pending and invalid states', t => {
    const run = fixture(t);
    const verified = run(['receipt', tag]);
    assert.equal(verified.status, 0, verified.stderr);
    assert.deepEqual(JSON.parse(verified.stdout), receipt);
    for (const status of ['processing', 'invalid']) {
        const pending = { ...receipt, status, appleBuildID: null, distribution: undefined, audiencePin: undefined };
        const result = run(['receipt', tag], { 'ios-receipt.json': pending });
        assert.equal(result.status, 0, result.stderr);
        assert.equal(JSON.parse(result.stdout).status, status);
        assert.match(result.stderr, /delivery unverified/);
        assert.deepEqual(result.dispatched, []);
    }
});

test('receipt rejects altered manifests and mismatched or incomplete owner-only evidence', t => {
    const run = fixture(t);
    for (const override of [
        { 'ios-receipt.json': undefined },
        { 'release-manifest.json': { ...manifest, source: newer } },
        { [`git/tags/${tagObject}`]: { tag, object: { type: 'commit', sha: newer }, message: JSON.stringify(manifest) } },
        ...[
            { build: '1000.0.43' }, { notesHash: digest('other') }, { source: newer }, { status: 'uploaded' },
            { distribution: 'external' }, { audiencePin: 'wrong' }, { appleBuildID: null },
        ].map(change => ({ 'ios-receipt.json': { ...receipt, ...change } })),
    ]) {
        const result = run(['receipt', tag], override);
        assert.equal(result.status, 1, result.stdout);
        assert.equal(result.stdout, '');
        assert.deepEqual(result.dispatched, []);
    }
});
