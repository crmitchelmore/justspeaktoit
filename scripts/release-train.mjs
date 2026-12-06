#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { validateDesktopReceipt, desktopQualificationComplete } from './desktop-release-lib.mjs';
import { runReleaseCommand } from './release-command.mjs';
import { readFileSync, writeFileSync, mkdirSync, mkdtempSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseCommits } from './release-notes-lib.mjs';
import { CATALOGUE_PATH, newAlphaChecks, pleaseTestMarkdown, previousDeliveredSource } from './alpha-testing-notes-lib.mjs';
import { buildCatalogue, mergeEntries } from './release-notes-catalogue-lib.mjs';
import { digest, validateManifest, surfaces, retiredSurfaces, frozenSurfaces, publicationSurfaces, stablePublicationSurfaces, notesFor, storeNotesFor, notesHTML, nextAllocation, canAdvance, assertStableVersionAdvance } from './release-train-lib.mjs';

const repo = process.env.GITHUB_REPOSITORY ?? 'crmitchelmore/justspeaktoit';
const run = runReleaseCommand;
const gh = (...args) => run('gh', args);
const git = (...args) => run('git', args);
const temp = mkdtempSync(join(tmpdir(), 'release-train-'));
const [command, ...args] = process.argv.slice(2);
const option = (name, fallback) => { const index = args.indexOf(`--${name}`); return index < 0 ? fallback : args[index+1]; };
const required = name => { const value=option(name); if(!value) throw Error(`--${name} required`); return value; };
const json = path => JSON.parse(readFileSync(path,'utf8'));
const save = (name, value) => { const path=join(temp,name); writeFileSync(path, typeof value === 'string' ? value : JSON.stringify(value,null,2)+'\n'); return path; };
const api = path => JSON.parse(gh('api', path));
const releases = () => JSON.parse(gh('api','--paginate','--slurp',`repos/${repo}/releases?per_page=100`)).flat();
function manifestFor(tag) {
    if (!/^(alpha-build|stable-candidate)-[1-9][0-9]*$/.test(tag)) throw Error('Invalid manifest tag');
    const annotation=git('for-each-ref','--format=%(contents)',`refs/tags/${tag}`);
    const manifest=validateManifest(JSON.parse(annotation));
    if(manifest.tag !== tag || git('rev-parse',`${tag}^{commit}`) !== manifest.source) throw Error('Manifest/tag source mismatch');
    return manifest;
}
function createAnnotatedTag(tag, source, manifest) {
    const message = JSON.stringify(manifest, null, 2) + '\n';
    const date = new Date(manifest.createdAt).toISOString().replace(/\.\d{3}Z$/, 'Z');
    const tagObject = JSON.parse(gh('api', '--method', 'POST', `repos/${repo}/git/tags`, '--input', save('git-tag.json', {
        tag,
        message,
        object: source,
        type: 'commit',
        tagger: {
            name: 'github-actions[bot]',
            email: 'github-actions[bot]@users.noreply.github.com',
            date
        }
    })));
    if (!/^[a-f0-9]{40}$/.test(tagObject?.sha ?? '')) throw Error(`Failed to create annotated tag object for ${tag}`);
    gh('api', '--method', 'POST', `repos/${repo}/git/refs`, '--input', save('git-ref.json', {
        ref: `refs/tags/${tag}`,
        sha: tagObject.sha
    }));
    git('fetch', '--no-tags', 'origin', `refs/tags/${tag}:refs/tags/${tag}`);
    const verified = manifestFor(tag);
    if (verified.source !== source || verified.tag !== tag) throw Error(`Fetched tag ${tag} failed verification`);
}
function upload(tag, name, value, clobber=false) {
    gh('release','upload',tag,save(name,value),'--repo',repo,...(clobber?['--clobber']:[]));
}
function output(name,value) { if(process.env.GITHUB_OUTPUT) writeFileSync(process.env.GITHUB_OUTPUT,`${name}=${value}\n`,{flag:'a'}); else console.log(`${name}=${value}`); }
// Read the protected squash commit itself. Jobs may check out a newer main
// while reconciling an older source. PR titles, labels and workflow inputs
// cannot grant publication authority.
function alphaSourceScope(source) {
    if (!/^[a-f0-9]{40}$/.test(source)) throw Error('Full source SHA required');
    const trailers = git('show', '-s', '--no-notes', '--format=%(trailers:key=JSTI-Alpha-Scope)', source, '--');
    if (!trailers) return 'ordinary';
    if (trailers.toLowerCase() === 'jsti-alpha-scope: ios-only') return 'ios-only';
    throw Error('Unknown or repeated JSTI-Alpha-Scope trailer; publication stopped');
}
function requireCurrentPrivateSource(source) {
    if (api(`repos/${repo}/git/ref/heads/main`).object?.sha !== source) {
        throw Error('Private iOS release source is no longer the current main head');
    }
}
function ci(source) {
    if(!/^[a-f0-9]{40}$/.test(source)) throw Error('Full source SHA required');
    git('merge-base','--is-ancestor',source,'origin/main');
    const runs=api(`repos/${repo}/actions/workflows/ci.yml/runs?head_sha=${source}&event=push&branch=main&per_page=100`).workflow_runs;
    const latest=runs.sort((a,b)=>b.run_number-a.run_number)[0];
    if(!latest || latest.conclusion !== 'success' || latest.status !== 'completed' || latest.head_repository.full_name !== repo) throw Error(`No successful main CI for ${source}`);
    return {id:latest.id,attempt:latest.run_attempt,url:latest.html_url};
}
// Alpha may ship before main CI finishes, but never once it has failed.
function ciNotFailed(source) {
    if(!/^[a-f0-9]{40}$/.test(source)) throw Error('Full source SHA required');
    git('merge-base','--is-ancestor',source,'origin/main');
    const runs=api(`repos/${repo}/actions/workflows/ci.yml/runs?head_sha=${source}&event=push&branch=main&per_page=100`).workflow_runs;
    const latest=runs.sort((a,b)=>b.run_number-a.run_number)[0];
    if(latest?.status === 'completed' && latest.conclusion === 'failure') throw Error(`Main CI failed for ${source}: ${latest.html_url}`);
}
function baseline(all, surface) {
    // Only a public non-prerelease receipt advances an Apple boundary. A
    // candidate, upload or review submission never counts as publication.
    if(surface === 'mac-direct') {
        const release=all.find(r=>!r.draft && !r.prerelease && /^mac-v\d+\.\d+\.\d+$/.test(r.tag_name));
        if(release) return git('rev-parse',`${release.tag_name}^{commit}`);
    }
    const receipt=all.find(r=>!r.draft && !r.prerelease && r.tag_name.startsWith(`published-${surface}-`));
    if(receipt) return git('rev-parse',`${receipt.tag_name}^{commit}`);
    const configured=json('Config/ReleasePipeline.json').publishedBaselines[surface];
    if(configured) return git('rev-parse',`${configured}^{commit}`);
    // No version has ever been published on this surface: full initial range.
    return git('rev-list','--max-parents=0','HEAD').split('\n')[0];
}
const fileAt = (rev, path) => { try { return git('show',`${rev}:${path}`); } catch { return ''; } };
const isAncestor = (ancestor, rev) => { try { git('merge-base','--is-ancestor',ancestor,rev); return true; } catch { return false; } };
// Human checks added since the last Alpha delivered on this surface.
function alphaTesting(manifests, all, surface, platform, source, fallback) {
    const previous=previousDeliveredSource({manifests,releases:all,surface,source,isAncestor}) ?? fallback;
    return pleaseTestMarkdown(newAlphaChecks({previous:fileAt(previous,CATALOGUE_PATH),current:fileAt(source,CATALOGUE_PATH),platform}));
}
function ensureRelease(manifest, all) {
    if(all.some(r=>r.tag_name===manifest.tag)) return;
    const bytes=JSON.stringify(manifest,null,2)+'\n';
    const body=`${manifest.tag}\n\nSource: ${manifest.source}\n\nPublication scope: ${manifest.alphaIOSOnly ? 'iOS Alpha only' : manifest.publicationScope ?? 'all'}\n\nManifest SHA-256: ${digest(bytes)}\n\n${publicationSurfaces(manifest).map(s=>`## ${s} ${manifest.surfaces[s].version} (${manifest.surfaces[s].build})\n${manifest.surfaces[s].notes}`).join('\n')}`;
    gh('release','create',manifest.tag,save('release-manifest.json',bytes),'--repo',repo,'--draft','--prerelease','--latest=false','--title',manifest.tag,'--notes-file',save('review.md',body));
}
if (command === 'alpha-source-scope') {
    output('scope', alphaSourceScope(required('source')));
} else if(command === 'allocate' || command === 'prepare') {
    // Restrict both automatic phases and explicitly dispatched ordinary builds.
    // No tag output means no downstream release workers are eligible.
    if (command === 'allocate' && !args.includes('--ios-alpha-update-version')
        && alphaSourceScope(required('source')) === 'ios-only') {
        console.log('iOS-only source: use the version-checked iOS Alpha update after green main CI.');
        process.exit(0);
    }
    const all=releases();
    const train=command === 'allocate' ? 'alpha' : 'stable';
    const scope=train === 'stable' ? option('scope', 'all') : undefined;
    const iosUpdateVersion = args.includes('--ios-alpha-update-version') ? required('ios-alpha-update-version') : undefined;
    if (iosUpdateVersion !== undefined && (train !== 'alpha' || option('require-ci','true') !== 'true'
        || !/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(iosUpdateVersion))) {
        throw Error('An iOS-only Alpha update requires a numeric version and green main CI');
    }
    const alphaIOSOnly = iosUpdateVersion !== undefined;
    const internalAudiencePin = args.includes('--internal-audience-pin') ? required('internal-audience-pin') : undefined;
    if (internalAudiencePin !== undefined && (!alphaIOSOnly || !/^(?:owner-auto\.)?[a-f0-9]{64}$/.test(internalAudiencePin))) {
        throw Error('Internal Alpha requires a frozen audience and an iOS-only update');
    }
    const selected=publicationSurfaces({train, ...(scope === undefined ? {} : {publicationScope:scope}),
        ...(alphaIOSOnly ? {alphaIOSOnly} : {})});
    const alpha=train === 'stable' ? manifestFor(required('alpha')) : null;
    const source=alpha?.source ?? required('source');
    // Only the Alpha fast phase may allocate before main CI passes; Stable
    // and every other path need the full green main run.
    const proof=train === 'alpha' && option('require-ci','true') === 'false' ? (ciNotFailed(source), null) : ci(source);
    if (alphaIOSOnly && !internalAudiencePin && alphaSourceScope(source) === 'ios-only') {
        throw Error('Scoped iOS source requires private internal Alpha distribution');
    }
    if(alpha) {
        if(alpha.train !== 'alpha' || alpha.alphaIOSOnly) throw Error('Select an ordinary Alpha build');
        const release=all.find(r=>r.tag_name===alpha.tag);
        for(const surface of selected) {
            const asset=release?.assets.find(a=>a.name===`${surface}-receipt.json`);
            if(!asset) throw Error(`Selected Alpha has no delivery receipt: ${surface}`);
            const receipt=JSON.parse(gh('api',`repos/${repo}/releases/assets/${asset.id}`,'-H','Accept: application/octet-stream'));
            if(receipt.status !== 'verified' || receipt.source !== alpha.source || receipt.build !== alpha.surfaces[surface].build || receipt.notesHash !== alpha.surfaces[surface].notesHash) throw Error(`Selected Alpha is not verified: ${surface} (status: ${receipt.status}). Run Reconcile Apple release delivery and retry once the receipt is verified.`);
        }
        if (selected.includes('mac-direct') && alpha.desktopQualification === 1) {
            const asset = release?.assets.find(a => a.name === 'desktop-qualification.json');
            if (!asset) throw Error('Selected Alpha has no desktop qualification receipt');
            validateDesktopReceipt(alpha, JSON.parse(gh('api', `repos/${repo}/releases/assets/${asset.id}`, '-H', 'Accept: application/octet-stream')));
        }
    }
    const tagNames=git('tag','--list',train === 'alpha'?'alpha-build-*':'stable-candidate-*').split('\n').filter(Boolean);
    // Annotated tags are the durable allocation ledger, including a crash
    // between pushing a tag and creating its draft GitHub release.
    const manifests=tagNames.map(tag=>manifestFor(tag));
    if(train === 'alpha') {
        const same=manifests.filter(m=>m.source === source && Boolean(m.alphaIOSOnly) === alphaIOSOnly
            && m.internalAudiencePin === internalAudiencePin && (!alphaIOSOnly || m.surfaces.ios.version === iosUpdateVersion)).sort((a,b)=>b.ordinal-a.ordinal)[0];
        if(same && option('rebuild','false') !== 'true') {
            if (internalAudiencePin) requireCurrentPrivateSource(source);
            ensureRelease(same,all); output('tag',same.tag); output('source',source); process.exit(0);
        }
    }
    const allocation=nextAllocation(manifests,train);
    const tag=`${train === 'alpha'?'alpha-build':'stable-candidate'}-${allocation.ordinal}`;
    const config=json('Config/ReleasePipeline.json');
    const versions=train === 'alpha' ? {...config.versions, ...(alphaIOSOnly ? {ios:iosUpdateVersion} : {})} : {mac:selected.includes('mac-direct') ? required('mac-version') : alpha.surfaces['mac-direct'].version,ios:required('ios-version')};
    const toolchains = {ios: alphaIOSOnly ? 'Xcode 27.2' : 'Xcode 27.0', mac: 'Xcode 26.2'};
    const manifest={schema:1,train,tag,source,...allocation,createdAt:new Date().toISOString(),ci:proof,
        ...(selected.includes('mac-direct') ? {desktopQualification:1} : {}),
        ...(alphaIOSOnly ? {alphaIOSOnly} : {}),
        ...(scope === undefined ? {} : {publicationScope:scope}),
        ...(internalAudiencePin ? {internalAudiencePin} : {}),
        selectedAlpha:alpha?.tag ?? null,toolchain:`macOS: ${toolchains.mac}, iOS: ${toolchains.ios}`,dependenciesHash:digest(git('show',`${source}:Package.resolved`)),surfaces:{}};
    for(const surface of frozenSurfaces(alpha)) {
        if(scope === 'ios-only' && surface !== 'ios') {
            // Retain the selected source's compatibility metadata without
            // requiring a Mac version, publication baseline or qualification.
            manifest.surfaces[surface]={...alpha.surfaces[surface],toolchain:alpha.surfaces[surface].toolchain ?? alpha.toolchain,build:surface === 'mac-direct' ? allocation.build : `${1000+Math.floor(allocation.ordinal/10000)}.${Math.floor(allocation.ordinal/100)%100}.${allocation.ordinal%100}`};
            continue;
        }
        const platform=surface === 'ios'?'ios':'mac';
        const base=train === 'alpha' ? git('rev-parse', `${source}^1`) : retiredSurfaces.includes(surface) ? manifest.surfaces['mac-direct'].baseline : baseline(all,surface);
        git('merge-base','--is-ancestor',base,source);
        const commits=parseCommits(git('log','--first-parent','--reverse','--format=%H%x1f%s%x1f%b%x1e',`${base}..${source}`));
        const notes=notesFor(commits,platform,`https://github.com/${repo}/compare/${base}...${source}`,train === 'alpha' ? alphaTesting(manifests,all,surface,platform,source,base) : '');
        const storeNotes=storeNotesFor({train,source,surface,notes},git);
        manifest.surfaces[surface]={toolchain:toolchains[platform],build:surface === "mac-direct" ? allocation.build : `${1000+Math.floor(allocation.ordinal/10000)}.${Math.floor(allocation.ordinal/100)%100}.${allocation.ordinal%100}`,version:versions[platform],baseline:base,notes,notesHash:digest(notes),storeNotes,storeNotesHash:digest(storeNotes),...(retiredSurfaces.includes(surface)?{retired:true}:{})};
    }
    validateManifest(manifest);
    if(train === 'stable' && selected.includes('mac-direct')) assertStableVersionAdvance(versions.mac, all.filter(r=>!r.draft && !r.prerelease && /^mac-v\d+\.\d+\.\d+$/.test(r.tag_name)).map(r=>r.tag_name.slice(5)));
    if (internalAudiencePin) requireCurrentPrivateSource(source);
    createAnnotatedTag(tag, source, manifest);
    ensureRelease(manifest,all);
    output('tag',tag); output('source',source);
} else if(command === 'configure') {
    const manifest=manifestFor(required('tag')); const surface=required('surface');
    if(!surfaces.includes(surface)) throw Error('Invalid surface');
    if(!publicationSurfaces(manifest).includes(surface)) throw Error('Worker surface is outside the approved publication scope');
    if(git('rev-parse','HEAD') !== manifest.source) throw Error('Worker checked out wrong source');
    // TestFlight and every Stable surface ship only a fully green main source.
    if(manifest.train === 'stable' || surface === 'ios') ci(manifest.source);
    if(digest(readFileSync('Package.resolved','utf8').trim()) !== manifest.dependenciesHash) throw Error('Dependency lock does not match tested source');
    const config=json('Sources/SpeakCore/Resources/ReleaseTrains.json')[manifest.train];
    const item=manifest.surfaces[surface];
    const values={TUIST_RELEASE_TRAIN:manifest.train,RELEASE_TRAIN:manifest.train,RELEASE_TAG:manifest.tag,
        RELEASE_SOURCE:manifest.source,TUIST_RELEASE_SOURCE:manifest.source,RELEASE_VERSION:item.version,BUILD_NUMBER:item.build,
        DOWNLOAD_TAG:manifest.train === "alpha" ? manifest.tag : `mac-v${item.version}`,
        CLI_VERSION:manifest.train === "alpha" ? `${item.version}-alpha.${manifest.ordinal}` : item.version,
        BUNDLE_ID:config[surface==='ios'?'iosBundleIdentifier':surface==='mac-store'?'storeMacBundleIdentifier':'directMacBundleIdentifier'],
        PRODUCT_NAME:surface==='ios'?config.directMacProductName:config[surface==='mac-store'?'storeMacProductName':'directMacProductName'],
        IOS_APP_GROUP:config.iosAppGroup,IOS_CLOUD_CONTAINER:config.iosCloudContainer,MAC_CLOUD_CONTAINER:config.cloudContainer,
        FEED_URL:config.feedURL,ARM64_FEED_URL:config.arm64FeedURL,TRAIN_DISPLAY_NAME:config.displayName,TRANSPORT_SERVICE:config.transportServiceType};
    if(!process.env.GITHUB_ENV) throw Error('Configure runs inside a release job');
    for(const [key,value] of Object.entries(values)) writeFileSync(process.env.GITHUB_ENV,`${key}=${value}\n`,{flag:'a'});
    writeFileSync('VERSION',item.version+'\n');
    const cataloguePath='Sources/SpeakCore/Resources/ReleaseNotes.json';
    const existing=json(cataloguePath).entries.filter(e=>(e.train??'stable') === manifest.train);
    if(manifest.train === 'alpha') {
        const published=new Set(releases().filter(r=>!r.draft && r.tag_name.startsWith('alpha-build-')).map(r=>r.tag_name));
        const history=git('tag','--list','alpha-build-*').split('\n').filter(tag=>published.has(tag))
            .map(manifestFor).filter(m=>m.ordinal < manifest.ordinal).sort((a,b)=>b.ordinal-a.ordinal).slice(0,12);
        for(const prior of history) {
            try { git('merge-base','--is-ancestor',prior.source,manifest.source); } catch { continue; }
            const previous=prior.surfaces[surface];
            existing.push({platform:surface==='ios'?'ios':'mac',train:'alpha',build:previous.build,version:previous.version,
                tag:prior.tag,publishedAt:prior.createdAt,markdown:previous.notes});
        }
    }
    const entry={platform:surface==='ios'?'ios':'mac',train:manifest.train,build:item.build,version:item.version,tag:manifest.tag,publishedAt:manifest.createdAt,markdown:item.notes};
    writeFileSync(cataloguePath,JSON.stringify(buildCatalogue({entries:mergeEntries(existing,[entry])}),null,2)+'\n');
    writeFileSync(join(process.env.RUNNER_TEMP,'release-notes.md'),item.notes);
    writeFileSync(join(process.env.RUNNER_TEMP,'release-notes.html'),notesHTML(manifest,surface));
    writeFileSync(join(process.env.RUNNER_TEMP,'release-manifest.json'),JSON.stringify(manifest,null,2)+'\n');
} else if(command === 'status') {
    const manifest=manifestFor(required('tag')); const surface=required('surface');
    const release=releases().find(r=>r.tag_name===manifest.tag);
    const asset=release?.assets.find(a=>a.name===`${surface}-receipt.json`);
    let status='missing';
    if(asset) {
        const receipt=JSON.parse(gh('api',`repos/${repo}/releases/assets/${asset.id}`,'-H','Accept: application/octet-stream'));
        if(receipt.source === manifest.source && receipt.build === manifest.surfaces[surface].build && receipt.notesHash === manifest.surfaces[surface].notesHash) status=receipt.status;
    }
    output('status',status);
} else if(command === 'receipt') {
    const manifest=manifestFor(required('tag')); const surface=required('surface');
    const receipt={source:manifest.source,build:manifest.surfaces[surface].build,notesHash:manifest.surfaces[surface].notesHash,run:process.env.GITHUB_RUN_ID,status:required('status'),assets:{}};
    for(const path of args.filter((v,i)=>i>0 && args[i-1]==='--asset')) receipt.assets[path.split('/').at(-1)]=digest(readFileSync(path));
    upload(manifest.tag,`${surface}-receipt.json`,receipt,true);
} else if(command === 'publish-alpha') {
    const manifest=manifestFor(required('tag')); if(manifest.train !== 'alpha') throw Error('Alpha only');
    ciNotFailed(manifest.source);
    const receiptAsset=releases().find(r=>r.tag_name===manifest.tag)?.assets.find(a=>a.name==='mac-direct-receipt.json');
    if(!receiptAsset) throw Error('No verified direct Alpha receipt');
    const receipt=JSON.parse(gh('api',`repos/${repo}/releases/assets/${receiptAsset.id}`,'-H','Accept: application/octet-stream'));
    if(receipt.status !== 'verified' || receipt.source !== manifest.source || receipt.build !== manifest.surfaces['mac-direct'].build || receipt.notesHash !== manifest.surfaces['mac-direct'].notesHash) throw Error('Direct Alpha is not verified');
    gh('release','edit',manifest.tag,'--repo',repo,'--draft=false','--prerelease','--latest=false');
    // Mutable pointer uses an explicit prerelease, never GitHub Latest.
    const all=releases(); const pointer=all.find(r=>r.tag_name==='alpha-latest');
    let current;
    if(pointer) { const directory=join(temp,'pointer'); mkdirSync(directory); gh('release','download','alpha-latest','--repo',repo,'--pattern','alpha-pointer.json','--dir',directory); current=json(join(directory,'alpha-pointer.json')); }
    if(current) {
        try { git('merge-base','--is-ancestor',current.source,manifest.source); }
        catch { console.log('Older source completed late; keeping newer Alpha pointer'); process.exit(0); }
    }
    if(canAdvance(current,manifest)) {
        if(!pointer) gh('release','create','alpha-latest','--repo',repo,'--target',manifest.source,'--prerelease','--latest=false','--title','Latest Alpha downloads','--notes','Alpha only. Stable downloads remain on the website.');
        // Single JSON pointer is atomically replaced. Website worker resolves
        // all assets against it, so feeds and CLI never mix two releases.
        upload('alpha-latest','alpha-pointer.json',{tag:manifest.tag,build:manifest.build,source:manifest.source},true);
    }
} else if(command === 'publish') {
    if(process.env.GITHUB_ACTOR !== repo.split('/')[0]) throw Error('Only the repository owner may approve Stable');
    const manifest=manifestFor(required('tag'));
    if(manifest.train !== 'stable') throw Error('Stable candidate required');
    const bytes=JSON.stringify(manifest,null,2)+'\n';
    if(required('approved-hash') !== digest(bytes)) throw Error('Approval does not match the frozen manifest');
    ci(manifest.source);
    const all=releases();
    for(const release of all.filter(r=>r.tag_name.startsWith('stable-candidate-'))) {
        const newer=manifestFor(release.tag_name);
        if(newer.ordinal > manifest.ordinal && publicationSurfaces(manifest).some(s=>publicationSurfaces(newer).includes(s) && newer.surfaces[s].version === manifest.surfaces[s].version)) {
            throw Error('A newer candidate supersedes this platform/version; prepare it again to select this source explicitly');
        }
    }
    const directory=join(temp,'approved'); mkdirSync(directory);
    gh('release','download',manifest.tag,'--repo',repo,'--dir',directory);
    const receipts=Object.fromEntries(surfaces.map(s=>[s,join(directory,`${s}-receipt.json`)]).filter(([,p])=>existsSync(p)).map(([s,p])=>[s,json(p)]));
    const verified=stablePublicationSurfaces(manifest,receipts);
    for(const surface of verified) {
        const receipt=receipts[surface];
        for(const [asset,hash] of Object.entries(receipt.assets)) {
            if(digest(readFileSync(join(directory,asset))) !== hash) throw Error(`Candidate asset changed: ${asset}`);
        }
    }
    if (manifest.desktopQualification === 1) validateDesktopReceipt(manifest, json(join(directory, 'desktop-qualification.json')));
    if (manifest.publicationScope === 'ios-only') {
        upload(manifest.tag,'approval.json',{manifestHash:digest(bytes),actor:process.env.GITHUB_ACTOR,run:process.env.GITHUB_RUN_ID,approvedAt:new Date().toISOString()},true);
        output('apple',JSON.stringify(verified));
        console.log(`Approved iOS-only Stable ${manifest.tag}; Apple review follows independently`);
        process.exit(0);
    }
    const direct=json(join(directory,'mac-direct-receipt.json'));
    if(Object.keys(direct.assets).length !== 8) throw Error('Direct Mac candidate must have both DMGs, feeds and signed CLI');
    const tag=`mac-v${manifest.surfaces['mac-direct'].version}`;
    const prior=all.find(r=>r.tag_name===tag);
    assertStableVersionAdvance(manifest.surfaces['mac-direct'].version, all.filter(r=>!r.draft && !r.prerelease && /^mac-v\d+\.\d+\.\d+$/.test(r.tag_name)).map(r=>r.tag_name.slice(5)), !!prior);
    if(prior && git('rev-parse',`${tag}^{commit}`) !== manifest.source) throw Error('Stable version already belongs to different source');
    upload(manifest.tag,'approval.json',{manifestHash:digest(bytes),actor:process.env.GITHUB_ACTOR,run:process.env.GITHUB_RUN_ID,approvedAt:new Date().toISOString()},true);
    if(!prior) {
        const existingTag=git('tag','--list',tag);
        if(existingTag && git('rev-parse',`${tag}^{commit}`) !== manifest.source) throw Error('Stable tag belongs to different source');
        if(!existingTag) git('tag',tag,manifest.source);
        git('push','origin',`refs/tags/${tag}`);
        gh('release','create',tag,...Object.keys(direct.assets).map(a=>join(directory,a)),save('release-manifest.json',manifest),
            '--repo',repo,'--draft','--latest=false','--title',tag,'--notes-file',save('notes.md',manifest.surfaces['mac-direct'].notes));
    }
    gh('release','edit',tag,'--repo',repo,'--draft=false','--prerelease=false','--latest=true');
    writeFileSync(join(process.env.RUNNER_TEMP,'release-manifest.json'),bytes);
    const assets=Object.keys(direct.assets);
    const arm=assets.find(a=>a.endsWith('-arm64.dmg')), universal=assets.find(a=>a.endsWith('-universal.dmg'));
    const cliArm=assets.find(a=>a.endsWith('-arm64.zip')), cliIntel=assets.find(a=>a.endsWith('-x86_64.zip'));
    execFileSync('bash',['scripts/update-homebrew-tap.sh',manifest.surfaces['mac-direct'].version,direct.assets[arm],direct.assets[universal],direct.assets[cliArm],direct.assets[cliIntel]],{stdio:'inherit',env:{...process.env,GH_TOKEN:process.env.HOMEBREW_TOKEN}});
    const apple=verified.filter(s=>s!=='mac-direct');
    output('apple',JSON.stringify(apple));
    for(const s of surfaces.filter(s=>!verified.includes(s))) console.log(`${s}: candidate not verified; not submitted with ${tag}`);
    console.log(`Published verified Stable ${tag}; Apple review follows independently`);
 } else if(command === 'withdraw') {
    const manifest=manifestFor(required('tag'));
    if(manifest.train !== 'stable') throw Error('Stable only');
    if(!publicationSurfaces(manifest).includes('mac-direct')) process.exit(0);
    const all=releases();
    const approvalAsset=all.find(r=>r.tag_name===manifest.tag)?.assets.find(a=>a.name==='approval.json');
    if(!approvalAsset) process.exit(0);
    const approval=JSON.parse(gh('api',`repos/${repo}/releases/assets/${approvalAsset.id}`,'-H','Accept: application/octet-stream'));
    if(approval.run !== process.env.GITHUB_RUN_ID || approval.manifestHash !== digest(JSON.stringify(manifest,null,2)+'\n')) process.exit(0);
    const tag=`mac-v${manifest.surfaces['mac-direct'].version}`;
    if(all.some(r=>r.tag_name===tag && !r.draft)) gh('release','edit',tag,'--draft=true','--repo',repo);
} else if(command === 'reconcile') {
    const config=json('Config/ReleasePipeline.json');
    if(!config.enabled) { console.log('Alpha activation awaits archive/device verification'); process.exit(0); }
    const adoption=git('log','--first-parent','--diff-filter=A','--format=%H','origin/main','--','scripts/release-train.mjs').split('\n')[0];
    if(!adoption) throw Error('Cannot determine Alpha adoption boundary');
    const runs=JSON.parse(gh('api','--paginate','--slurp',`repos/${repo}/actions/workflows/ci.yml/runs?event=push&branch=main&status=success&per_page=100`)).flatMap(p=>p.workflow_runs);
    const existing=releases();
    const pointerAsset=existing.find(r=>r.tag_name==='alpha-latest')?.assets.find(a=>a.name==='alpha-pointer.json');
    const pointer=pointerAsset ? JSON.parse(gh('api',`repos/${repo}/releases/assets/${pointerAsset.id}`,'-H','Accept: application/octet-stream')) : null;
    const allocated=new Map(existing.filter(r=>r.tag_name.startsWith('alpha-build-') && !manifestFor(r.tag_name).alphaIOSOnly).sort((a,b)=>Number(a.tag_name.split('-').at(-1))-Number(b.tag_name.split('-').at(-1))).map(r=>[git('rev-parse',`${r.tag_name}^{commit}`),r]));
    const active=JSON.parse(gh('api','--paginate','--slurp',`repos/${repo}/actions/workflows/alpha-release.yml/runs?per_page=100`)).flatMap(p=>p.workflow_runs).filter(r=>r.status !== 'completed');
    // Alpha builds only the newest successful main source: each build holds
    // the shared hosted macOS queue for hours, and a newer build supersedes
    // every older one. Older sources are never caught up; an explicit
    // workflow_dispatch with a source still builds any commit on demand.
    for(const r of runs.sort((a,b)=>b.run_number-a.run_number)) {
        try {git('merge-base','--is-ancestor',adoption,r.head_sha);} catch {continue;}
        // Do not redispatch a held source hourly or publish an older source in its place.
        if (alphaSourceScope(r.head_sha) === 'ios-only') break;
        if(active.some(a=>a.display_title === `Alpha ${r.head_sha}`)) break;
        const allocatedRelease=allocated.get(r.head_sha);
        if(allocatedRelease) {
            const allocatedManifest=manifestFor(allocatedRelease.tag_name);
            let complete=true;
            let invalidAppleUpload=false;
            for(const surface of surfaces) {
                const asset=allocatedRelease.assets.find(a=>a.name===`${surface}-receipt.json`);
                if(!asset) {complete=false;continue;}
                const receipt=JSON.parse(gh('api',`repos/${repo}/releases/assets/${asset.id}`,'-H','Accept: application/octet-stream'));
                const item=allocatedManifest.surfaces[surface];
                const matches=receipt.source === allocatedManifest.source && receipt.build === item.build && receipt.notesHash === item.notesHash;
                if(matches && surface !== 'mac-direct' && receipt.status === 'invalid') invalidAppleUpload=true;
                if(receipt.status !== 'verified' || !matches) complete=false;
            }
            if (allocatedManifest.desktopQualification === 1) {
                const asset = allocatedRelease.assets.find(a => a.name === 'desktop-qualification.json');
                const receipt = asset ? JSON.parse(gh('api', `repos/${repo}/releases/assets/${asset.id}`, '-H', 'Accept: application/octet-stream')) : null;
                if (!desktopQualificationComplete(allocatedManifest, receipt)) complete = false;
            }
            // A frozen rejected binary cannot be repaired by uploading it again.
            // Keep its evidence; explicit --rebuild allocates a fresh attempt.
            // Newer successful sources remain eligible and do not lose a slot.
            if(invalidAppleUpload) {
                console.log(`${allocatedRelease.tag_name}: invalid Apple upload requires an explicit new build attempt.`);
                break;
            }
            if(complete && !allocatedRelease.draft && pointer && !canAdvance(pointer,allocatedManifest)) break;
        }
        gh('workflow','run','alpha-release.yml','--repo',repo,'--ref','main','-f',`source=${r.head_sha}`);
        break;
    }
} else { throw Error(`Unknown command ${command}`); }
