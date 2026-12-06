import { createHash } from 'node:crypto';
import { deterministicNotes, filterCommitsForTrack, markdownToHTML } from './release-notes-lib.mjs';

export const digest = value => createHash('sha256').update(value).digest('hex');
// The Mac App Store surface is retired: its sandbox breaks core dictation features.
// Historical manifests may still carry a mac-store entry; it is never dispatched or receipted.
export const surfaces = ['mac-direct', 'ios'];
export const retiredSurfaces = ['mac-store'];
// Scope is part of the frozen owner-approved manifest. Omitted scope preserves
// historical combined candidates; an iOS-only candidate cannot publish Mac.
export function publicationSurfaces(manifest) {
    if (manifest.internalAudiencePin !== undefined && (manifest.alphaIOSOnly !== true ||
        typeof manifest.internalAudiencePin !== 'string' || !/^(?:owner-auto\.)?[a-f0-9]{64}$/.test(manifest.internalAudiencePin))) {
        throw Error('Invalid internal Alpha audience');
    }
    if (manifest.alphaIOSOnly !== undefined) {
        if (manifest.train !== 'alpha' || manifest.alphaIOSOnly !== true || manifest.publicationScope !== undefined) {
            throw Error('Invalid iOS-only Alpha scope');
        }
        return ['ios'];
    }
    if (manifest.publicationScope === undefined) return surfaces;
    if (manifest.train !== 'stable' || !['all', 'ios-only'].includes(manifest.publicationScope)) {
        throw Error('Invalid Stable publication scope');
    }
    return manifest.publicationScope === 'ios-only' ? ['ios'] : surfaces;
}
// Stable workers run the selected Alpha's exact source, whose validator may still
// require retired surfaces. Freeze a compatibility entry only for those sources.
// Direct Mac Stable publication requires its own verified receipt; each Apple
// surface is submitted only when its candidate receipt verified independently.
export function stablePublicationSurfaces(manifest, receipts) {
    const publish = [];
    for (const surface of publicationSurfaces(manifest)) {
        const receipt = receipts[surface];
        const required = surface === 'mac-direct' || manifest.publicationScope === 'ios-only';
        if (!receipt && !required) continue;
        if (!receipt) throw Error(`Candidate not verified: ${surface}`);
        const matches = receipt.source === manifest.source && receipt.build === manifest.surfaces[surface].build
            && receipt.notesHash === manifest.surfaces[surface].notesHash;
        if (receipt.status === 'verified' && !matches) throw Error(`Candidate receipt does not match manifest: ${surface}`);
        if (receipt.status !== 'verified') {
            if (required) throw Error(`Candidate not verified: ${surface}`);
            continue;
        }
        publish.push(surface);
    }
    return publish;
}
export const frozenSurfaces = alpha => [...surfaces, ...retiredSurfaces.filter(s => alpha?.surfaces?.[s])];
export function validateManifest(manifest) {
    if (manifest.schema !== 1 || !['alpha', 'stable'].includes(manifest.train)) throw Error('Invalid release manifest');
    publicationSurfaces(manifest);
    if ((manifest.publicationScope === 'ios-only' || manifest.alphaIOSOnly) && manifest.desktopQualification !== undefined) throw Error('iOS-only candidate must not require desktop qualification');
    if (manifest.desktopQualification !== undefined && manifest.desktopQualification !== 1) throw Error('Unsupported desktop qualification contract');
    if (!/^[a-f0-9]{40}$/.test(manifest.source)) throw Error('A full immutable source SHA is required');
    if (!/^(alpha-build|stable-candidate)-[1-9][0-9]*$/.test(manifest.tag)) throw Error('Invalid release tag');
    if (!manifest.tag.startsWith(manifest.train === 'alpha' ? 'alpha-build-' : 'stable-candidate-')) throw Error('Release tag/train mismatch');
    if (!/^\d+$/.test(manifest.build)) throw Error('Invalid upload build');
    if (!Number.isSafeInteger(manifest.ordinal) || manifest.ordinal < 1 || !manifest.tag.endsWith(`-${manifest.ordinal}`)) throw Error('Invalid allocation ordinal');
    if (!/^[a-f0-9]{64}$/.test(manifest.dependenciesHash)) throw Error('Missing frozen dependency hash');
    for (const surface of [...surfaces, ...retiredSurfaces.filter(s => manifest.surfaces[s])]) {
        const item = manifest.surfaces[surface];
        if (!item) throw Error(`Missing release surface: ${surface}`);
        if (!/^\d+(?:\.\d+){0,2}$/.test(item.build)) throw Error("Missing per-surface build number");
        if (surface === 'mac-direct' && item.build !== manifest.build) throw Error('Direct build does not match allocation');
        if (surface !== 'mac-direct' && !/^[1-9]\d{0,3}(?:\.\d{1,2}){0,2}$/.test(item.build)) throw Error('Invalid Apple upload build components');
        if (item.storeNotes.length > 4000) throw Error('Store notes exceed the frozen Apple text limit');
        if (!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(item.version)) throw Error('Apple marketing versions must be numeric X.Y.Z');
        if (!/^[a-f0-9]{40}$/.test(item.baseline)) throw Error('Missing published baseline');
        if (digest(item.notes) !== item.notesHash) throw Error(`Notes hash mismatch: ${surface}`);
        if (digest(item.storeNotes) !== item.storeNotesHash) throw Error(`Store notes hash mismatch: ${surface}`);
    }
    return manifest;
}

// A revert and its reverted commit cancel only when both are within this range.
// Reverts of already-published behaviour remain visible in the release notes.
export function effectiveCommits(commits) {
    const removed = new Set();
    for (const commit of [...commits].reverse()) {
        if (removed.has(commit.sha)) continue;
        const target = commit.body.match(/This reverts commit ([a-f0-9]{40})\./)?.[1];
        if (target && commits.some(c => c.sha === target)) {
            removed.add(commit.sha); removed.add(target);
        }
    }
    const seen = new Set();
    return commits.filter(c => !removed.has(c.sha)).filter(c => {
        const key = c.sha;
        if (seen.has(key)) return false;
        seen.add(key); return true;
    });
}
export function notesFor(commits, platform, compareURL, testing = '') {
    return deterministicNotes({commits: filterCommitsForTrack(effectiveCommits(commits), platform), compareURL, testing});
}
export function storeNotesFor({train, source, surface, notes}, git) {
    if (train === 'stable') {
        const path = `Config/StoreNotes/${surface}.md`;
        if (git('ls-tree', '--name-only', source, '--', path)) {
            const override = git('show', `${source}:${path}`).trim();
            if (override.length > 4000) throw Error(`${path} at ${source} exceeds the 4,000-character store notes limit (${override.length})`);
            if (override) return override;
        }
    }
    return notes.length <= 4000 ? notes : notes.slice(0,3900)+'\nFull release notes are available in the app.';
}
export function notesHTML(manifest, surface) { return markdownToHTML(manifest.surfaces[surface].notes); }
export function canAdvance(current, incoming) { return !current || BigInt(incoming.build) > BigInt(current.build); }
export function nextAllocation(manifests, train, now = Date.now()) {
    const ordinal = 1 + Math.max(0, ...manifests.filter(m => m.train === train).map(m => m.ordinal));
    // Preserve the existing direct-Mac YYYYMMDDHHmm update ordering.
    // Apple uploads use a separate small counter in each surface entry.
    const timestamp = Number(new Date(now).toISOString().replace(/\D/g, "").slice(0,12));
    const build = String(Math.max(timestamp, ...manifests.map(m => Number(m.build) + 1)));
    return {ordinal, build};
}

// A fresh Stable version must advance the published semantic version. An
// idempotent retry of the same version is checked separately against its source.
export function assertStableVersionAdvance(next, published, retry = false) {
    const compare = (a, b) => {
        const left = a.split('.').map(BigInt), right = b.split('.').map(BigInt);
        for (let i=0;i<3;i++) if(left[i] !== right[i]) return left[i] > right[i] ? 1 : -1;
        return 0;
    };
    for (const version of published) {
        const order = compare(next, version);
        if (order < 0 || (order === 0 && !retry)) throw Error('Stable version must advance published releases');
    }
}
