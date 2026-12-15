import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const train = resolve('scripts/release-train.mjs');
const trailer = 'JSTI-Alpha-Scope: ios-only';

test('release routing uses the selected commit and fails closed on ambiguous intent', t => {
    const cwd = mkdtempSync(join(tmpdir(), 'jsti-scope-'));
    t.after(() => rmSync(cwd, { recursive: true, force: true }));
    const git = (...args) => execFileSync('git', args, { cwd, encoding: 'utf8' }).trim();
    git('init', '--quiet');
    git('config', 'user.name', 'Fixture');
    git('config', 'user.email', 'fixture@example.test');
    const commit = (body) => {
        git('-c', 'commit.gpgSign=false', 'commit', '--allow-empty', '-qm', 'Fixture', '-m', body);
        return git('rev-parse', 'HEAD');
    };
    const ordinary = commit('This commit has no release instruction.');
    git('update-ref', 'refs/remotes/origin/main', ordinary);
    const scoped = commit(trailer);
    const author = 'Co-authored-by: Contributor <contributor@example.test>';
    const attributed = commit(`Body\n\n${trailer}\n\n${author}`);
    const multipleAuthors = commit(`${trailer}\n\n${author}\n${author}`);
    const ordinaryWithAuthor = commit(`Body\n\n${author}`);
    const invalid = commit('JSTI-Alpha-Scope: unknown');
    const repeated = commit(trailer + '\n' + trailer);
    const buried = commit(`${trailer}\n\nMore text\n\n${author}`);
    const ambiguous = commit(`${trailer}\n\n${trailer}\n\n${author}`);
    const bin = join(cwd, 'bin');
    mkdirSync(bin);
    writeFileSync(join(bin, 'gh'), `#!/bin/sh
if [ "$1" = api ] && [ "$2" = --paginate ] && [ "$3" = --slurp ]; then
    echo '[[]]'
    exit 0
fi
echo 'Unexpected GitHub call' >&2
exit 87
`, { mode: 0o755 });
    const env = { ...process.env, PATH: bin + ':' + process.env.PATH };
    delete env.GITHUB_OUTPUT;
    const run = (command, sha, ...args) => spawnSync(process.execPath,
        [train, command, '--source', sha, ...args], { cwd, env, encoding: 'utf8' });
    assert.equal(run('alpha-source-scope', ordinary).stdout.trim(), 'scope=ordinary');
    assert.equal(run('alpha-source-scope', ordinaryWithAuthor).stdout.trim(), 'scope=ordinary');
    assert.equal(run('alpha-source-scope', scoped).stdout.trim(), 'scope=ios-only');
    assert.equal(run('alpha-source-scope', attributed).stdout.trim(), 'scope=ios-only');
    assert.equal(run('alpha-source-scope', multipleAuthors).stdout.trim(), 'scope=ios-only');
    for (const sha of [invalid, repeated, buried, ambiguous, 'not-a-sha', 'f'.repeat(40)]) {
        assert.notEqual(run('alpha-source-scope', sha).status, 0);
    }
    const unmerged = run('allocate', scoped, '--ios-alpha-update-version', '9.0.0');
    assert.notEqual(unmerged.status, 0);
    assert.match(unmerged.stderr, /merge-base --is-ancestor/);
    for (const ci of ['true', 'false']) {
        const result = run('allocate', attributed, '--require-ci', ci, '--rebuild', 'true');
        assert.equal(result.status, 0, result.stderr);
        assert.doesNotMatch(result.stdout, /^tag=/m);
    }
});

test('the landing deploy requires an explicitly ordinary result for its own SHA', () => {
    const workflow = readFileSync(resolve('.github/workflows/deploy-landing-page.yml'), 'utf8');
    const verify = workflow.indexOf('npm test');
    const scope = workflow.indexOf('alpha-source-scope --source "$GITHUB_SHA"');
    const upload = workflow.indexOf('uses: cloudflare/wrangler-action@');
    assert.ok(verify >= 0 && verify < scope && scope < upload);
    assert.match(workflow.slice(scope, upload), /steps\.publication\.outputs\.scope == 'ordinary'/);
});

test('internal export pins the manifest, restricts the IPA and checks audience before the only upload', () => {
    const workflow = readFileSync(resolve('.github/workflows/release-ios.yml'), 'utf8');
    const match = workflow.indexOf('(.internalAudiencePin // "") == $pin');
    const internal = workflow.indexOf('Add :testFlightInternalTestingOnly bool true');
    assert.match(workflow.slice(match, internal), /Add :manageAppVersionAndBuildNumber bool false/);
    assert.match(workflow.slice(match, internal), /DTSDKName raw/);
    const policy = workflow.indexOf('Select keyboard capture policy');
    const stamp = workflow.indexOf('Stamp immutable app metadata');
    assert.ok(policy >= 0 && policy < stamp);
    const source = workflow.indexOf('Check private release source immediately before export');
    assert.ok(source > 0 && source < internal);
    assert.match(workflow.slice(source, internal), /git\/ref\/heads\/main/);
    const selection = workflow.slice(policy, stamp);
    assert.ok(selection.includes('echo "TUIST_IOS_KEYBOARD_DIRECT_CAPTURE=0" >> "$GITHUB_ENV"'));
    assert.ok(selection.includes('echo "TUIST_IOS_KEYBOARD_WEB_CAPTURE=$web" >> "$GITHUB_ENV"'));
    assert.ok(selection.includes('echo "web=$web" >> "$GITHUB_OUTPUT"'));
    const metadata = workflow.slice(workflow.indexOf('Verify Archived App Metadata'), source);
    const expected = 'EXPECTED_WEB: ${{ steps.keyboard.outputs.web }}';
    assert.ok(metadata.includes(expected));
    assert.ok(metadata.includes('git show "$POLICY_SHA:scripts/verify-keyboard-capture.py"'));
    assert.ok(metadata.includes('python3 "$RUNNER_TEMP/verify-keyboard-capture.py" "$KEYBOARD_PATH" --expect-web "$EXPECTED_WEB"'));
    const beforeExport = workflow.slice(workflow.indexOf('      - name: Export IPA'), internal);
    assert.ok(beforeExport.includes(expected));
    const recheck = beforeExport.split('        run: |\n')[1].split('          APP_PROFILE_UUID=')[0];
    const owner = 'owner-auto.' + 'a'.repeat(64);
    const exportStatus = (pin, expectedWeb, web = expectedWeb, direct = '0') =>
        spawnSync('bash', ['-e', '-c', recheck], { env: {
            INTERNAL_PIN: pin, EXPECTED_WEB: expectedWeb, TUIST_IOS_KEYBOARD: '1',
            TUIST_IOS_KEYBOARD_WEB_CAPTURE: web, TUIST_IOS_KEYBOARD_DIRECT_CAPTURE: direct,
        } }).status;
    assert.equal(exportStatus(owner, '1'), 0);
    assert.equal(exportStatus('', '0'), 0);
    assert.notEqual(exportStatus('', '1'), 0);
    assert.notEqual(exportStatus('a'.repeat(64), '1'), 0);
    assert.notEqual(exportStatus(owner, '1', '0'), 0);
    assert.notEqual(exportStatus('', '0', '1'), 0);
    assert.notEqual(exportStatus(owner, '1', '1', '1'), 0);
    assert.notEqual(exportStatus('', ''), 0);
    const audit = workflow.indexOf('ruby scripts/release-apple.rb check-internal-audience');
    const upload = workflow.indexOf('xcodebuild -exportArchive');
    assert.ok(match > 0 && match < internal && internal < audit && audit < upload);
    assert.equal(workflow.indexOf('xcodebuild -exportArchive', upload + 1), -1);
    const allocation = readFileSync(resolve('.github/workflows/alpha-release.yml'), 'utf8');
    assert.match(allocation, /test "\$GITHUB_REF" = refs\/heads\/main\s+test "\$SOURCE" = "\$GITHUB_SHA"/);
    assert.ok(allocation.indexOf('Check manual internal release inputs') < allocation.indexOf('Allocate the iOS-only update'));
});

test('automatic owner discovery cannot allocate and both publishing modes require their own pin', () => {
    const workflow = readFileSync(resolve('.github/workflows/alpha-release.yml'), 'utf8');
    const check = workflow.split('      - name: Check manual internal release inputs')[1].split('      - name:')[0];
    const shell = check.split('        run: |\n')[1];
    const pin = 'a'.repeat(64);
    const status = (mode, target, ref = 'refs/heads/main', source = 'head') =>
        spawnSync('bash', ['-e', '-c', shell], {env: {MODE: mode, PIN: target, GITHUB_REF: ref,
            SOURCE: source, GITHUB_SHA: 'head'}}).status;
    assert.equal(status('internal', pin), 0);
    assert.notEqual(status('internal', 'owner-auto.' + pin), 0);
    assert.notEqual(status('owner-auto', pin), 0);
    assert.equal(status('owner-auto', 'owner-auto.' + pin), 0);
    assert.notEqual(status('owner-auto', 'owner-auto.' + pin, 'refs/heads/other'), 0);
    assert.notEqual(status('owner-auto', 'owner-auto.' + pin, 'refs/heads/main', 'stale'), 0);
    assert.equal(status('owner-check', ''), 0);
    const gate = workflow.split('      - name: Allocate the iOS-only update from green main CI')[1].split('        env:')[0];
    assert.ok(gate.includes("inputs.ios_mode == 'owner-auto'") && !gate.includes('owner-check'));
});
