#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { isDeepStrictEqual, parseArgs } from 'node:util';
import { runReleaseCommand } from '../release-command.mjs';
import { validateManifest } from '../release-train-lib.mjs';

const repo = 'crmitchelmore/justspeaktoit';
const host = 'github.com';
const workflow = 'alpha-release.yml';
const workflowPath = `.github/workflows/${workflow}`;
const versionCheckStep = "Read Apple's iOS Alpha version floor";
const allocationStep = 'Allocate the iOS-only update from green main CI';
const shaPattern = /^[a-f0-9]{40}$/;
const pinPattern = /^owner-auto\.[a-f0-9]{64}$/;
const versionPattern = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/;
const idPattern = /^[1-9][0-9]*$/;
const usage = `Usage:
  node scripts/ios/owner-testflight.mjs [check [--source SHA] [--dispatch]]
  node scripts/ios/owner-testflight.mjs deliver --source SHA --check-run RUN_ID --version X.Y.Z --fingerprint owner-auto.HASH [--dispatch]
  node scripts/ios/owner-testflight.mjs receipt alpha-build-N

Check and deliver preview by default. Check --dispatch starts a read-only
Apple check. Deliver requires the successful check run, its source and
fingerprint, and an approved version above its observed Apple floor.
Receipt reads the recorded status from GitHub.`;

const gh = (...args) => runReleaseCommand('gh', args);
const api = path => JSON.parse(gh('api', '--hostname', host, `repos/${repo}/${path}`));
const mainHead = () => api('git/ref/heads/main').object?.sha;

function requireCurrentMain(source) {
    if (mainHead() !== source) throw Error('Source is no longer the current GitHub main head.');
}

function requireScopedGreenMain(source) {
    const commit = api(`git/commits/${source}`);
    if (commit.sha !== source || typeof commit.message !== 'string') {
        throw Error('GitHub did not return the requested main commit.');
    }
    const trailers = execFileSync('git', ['--git-dir=/dev/null', 'interpret-trailers', '--parse'], {
        encoding: 'utf8',
        env: { ...process.env, GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_COUNT: '0' },
        input: commit.message,
    }).trim().toLowerCase().split('\n').filter(line => line.startsWith('jsti-alpha-scope:'));
    if (trailers.length !== 1 || trailers[0] !== 'jsti-alpha-scope: ios-only') {
        throw Error(`Main ${source} is not scoped for owner-only delivery. Include exactly one `
            + 'JSTI-Alpha-Scope: ios-only commit trailer in the next PR squash commit, then retry after main CI passes.');
    }

    const { workflow_runs: runs } = api(`actions/workflows/ci.yml/runs?head_sha=${source}&event=push&branch=main&per_page=100`);
    const latest = runs.sort((a, b) => b.run_number - a.run_number)[0];
    if (latest?.head_sha !== source || latest.head_repository?.full_name !== repo
        || latest.head_branch !== 'main' || latest.event !== 'push'
        || latest.status !== 'completed' || latest.conclusion !== 'success') {
        throw Error('The latest full main push CI run for this source must be green.');
    }
}

function checkedValue(log, label) {
    const values = log.split(/\r?\n/).flatMap(line => {
        const message = line.replace(/^\d{4}-\d\d-\d\dT\S+Z /, '');
        return message.startsWith(label) ? [message.slice(label.length).trim()] : [];
    });
    return values.length === 1 ? values[0] : undefined;
}

function requireOwnerCheck(runID, source, version, fingerprint) {
    const path = `actions/runs/${runID}`;
    const run = api(path);
    if (run.path !== workflowPath || run.head_sha !== source || run.head_repository?.full_name !== repo
        || run.head_branch !== 'main' || run.event !== 'workflow_dispatch'
        || run.status !== 'completed' || run.conclusion !== 'success'
        || !Number.isSafeInteger(run.run_attempt) || run.run_attempt < 1) {
        throw Error('Use a successful Alpha owner-check run for this main SHA.');
    }

    const { jobs } = api(`${path}/attempts/${run.run_attempt}/jobs?per_page=100`);
    const check = jobs.find(job => job.name === 'allocate-ios-update');
    const steps = check?.steps ?? [];
    if (check?.conclusion !== 'success' || !Number.isSafeInteger(check.id) || check.id < 1
        || !steps.some(step => step.name === versionCheckStep && step.conclusion === 'success')
        || !steps.some(step => step.name === allocationStep && step.conclusion === 'skipped')) {
        throw Error('The selected run did not complete the read-only owner-check.');
    }
    const log = gh('api', '--hostname', host, `repos/${repo}/actions/jobs/${check.id}/logs`, '--allow-escape-sequences');
    const observedPin = checkedValue(log, 'Verified automatic owner audience: ');
    const floor = checkedValue(log, 'Highest observed iOS Alpha marketing version: ');
    if (observedPin !== fingerprint || !versionPattern.test(floor ?? '')) {
        throw Error('The successful owner-check must report the approved fingerprint and a valid version floor.');
    }
    const candidate = version.split('.').map(BigInt);
    const minimum = floor.split('.').map(BigInt);
    const difference = candidate.findIndex((part, index) => part !== minimum[index]);
    if (difference === -1 || candidate[difference] < minimum[difference]) {
        throw Error(`The approved version must exceed the observed Apple floor ${floor}.`);
    }
}

function readReceipt(tag) {
    if (!/^alpha-build-[1-9][0-9]*$/.test(tag)) throw Error('Use an immutable alpha-build-N tag.');
    const asset = name => JSON.parse(gh('release', 'download', tag, '--repo', `${host}/${repo}`,
        '--pattern', name, '--output', '-'));
    const ref = api(`git/ref/tags/${tag}`).object;
    if (ref?.type !== 'tag' || !shaPattern.test(ref.sha ?? '')) {
        throw Error('Expected an immutable annotated Alpha tag.');
    }
    const annotation = api(`git/tags/${ref.sha}`);
    const manifest = validateManifest(JSON.parse(annotation.message));
    const ios = manifest.surfaces.ios;
    if (manifest.tag !== tag || manifest.train !== 'alpha' || manifest.alphaIOSOnly !== true
        || !pinPattern.test(manifest.internalAudiencePin)) {
        throw Error('This tag has no owner-only automatic iOS Alpha manifest.');
    }
    if (annotation.tag !== tag || annotation.object?.type !== 'commit' || annotation.object.sha !== manifest.source
        || !isDeepStrictEqual(asset('release-manifest.json'), manifest)) {
        throw Error('The release manifest does not match its annotated tag.');
    }
    const receipt = asset('ios-receipt.json');
    if (receipt.source !== manifest.source || receipt.build !== ios.build || receipt.notesHash !== ios.notesHash
        || (receipt.distribution !== undefined && receipt.distribution !== 'internal_only')
        || (receipt.audiencePin !== undefined && receipt.audiencePin !== manifest.internalAudiencePin)) {
        throw Error('The iOS receipt does not match the owner-only manifest.');
    }
    if (!['verified', 'processing', 'invalid'].includes(receipt.status)) throw Error('Unknown owner-only receipt status.');
    if (receipt.status === 'verified') {
        if (receipt.distribution !== 'internal_only' || receipt.audiencePin !== manifest.internalAudiencePin
            || typeof receipt.appleBuildID !== 'string' || !receipt.appleBuildID.trim()) {
            throw Error('The iOS receipt is missing verified owner-only delivery evidence.');
        }
    } else {
        console.error(`Owner-only delivery unverified for ${tag} (${receipt.status}).`);
    }
    console.log(JSON.stringify(receipt, null, 2));
}

function main() {
    const [mode = 'check', ...args] = process.argv.slice(2);
    if (mode === '--help' || mode === '-h') {
        console.log(usage);
        return;
    }
    if (mode === 'receipt' && args.length === 1) return readReceipt(args[0]);
    if (mode !== 'check' && mode !== 'deliver') throw Error(usage);
    const delivery = mode === 'deliver';
    const { values, tokens } = parseArgs({
        args,
        tokens: true,
        options: {
            dispatch: { type: 'boolean' },
            source: { type: 'string' },
            ...(delivery ? {
                'check-run': { type: 'string' },
                version: { type: 'string' },
                fingerprint: { type: 'string' },
            } : {}),
        },
    });
    if (new Set(tokens.map(token => token.name)).size !== tokens.length) throw Error('Supply each option once.');
    if ((delivery || values.source !== undefined) && !shaPattern.test(values.source ?? '')) {
        throw Error('Supply the full approved main SHA with --source.');
    }
    if (delivery && (!idPattern.test(values['check-run'] ?? '') || !versionPattern.test(values.version ?? '')
        || !pinPattern.test(values.fingerprint ?? ''))) {
        throw Error('Supply --check-run RUN_ID and the explicitly approved --version X.Y.Z and --fingerprint owner-auto.HASH.');
    }

    const source = values.source ?? mainHead();
    if (!shaPattern.test(source ?? '')) throw Error('Cannot resolve GitHub main to a full commit SHA.');
    requireCurrentMain(source);
    requireScopedGreenMain(source);
    if (delivery) requireOwnerCheck(values['check-run'], source, values.version, values.fingerprint);

    const inputs = [`ios_mode=${delivery ? 'owner-auto' : 'owner-check'}`, `source=${source}`];
    if (delivery) inputs.push(`ios_version=${values.version}`, `internal_audience_pin=${values.fingerprint}`);
    console.log(`${values.dispatch ? 'Dispatching' : 'Preview'} ${repo} on main`);
    console.log(inputs.join('\n'));
    if (!values.dispatch) {
        console.log('Pass --dispatch to start this workflow.');
        return;
    }

    requireCurrentMain(source);
    const run = gh('workflow', 'run', workflow, '--repo', `${host}/${repo}`, '--ref', 'main',
        ...inputs.flatMap(input => ['--raw-field', input]));
    console.log(run || `Workflow requested. Find it at https://${host}/${repo}/actions/workflows/${workflow}`);
    console.log(delivery
        ? 'Find the immutable Alpha tag in the iOS job and use receipt alpha-build-N to read delivery status.'
        : `Read the run summary or use gh run view RUN_ID --repo ${repo} --log for the fingerprint and version floor.`);
}

try {
    main();
} catch (error) {
    console.error(error.message);
    process.exitCode = 1;
}
