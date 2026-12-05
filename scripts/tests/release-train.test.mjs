import test from 'node:test';
import assert from 'node:assert/strict';
import {digest, validateManifest, frozenSurfaces, publicationSurfaces, stablePublicationSurfaces, nextAllocation, effectiveCommits, notesFor, storeNotesFor, canAdvance} from '../release-train-lib.mjs';
import {mergeEntries} from '../release-notes-catalogue-lib.mjs';
import {execFileSync} from 'node:child_process';
import {mkdtempSync,mkdirSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
const source='a'.repeat(40), prior='b'.repeat(40);

function storeNotesRepo(t, files) {
 const root=mkdtempSync(join(tmpdir(),'store-notes-'));t.after(()=>rmSync(root,{recursive:true,force:true}));
 const git=(...args)=>execFileSync('git',args,{cwd:root,encoding:'utf8'}).trim();
 git('init','-q');
 mkdirSync(join(root,'Config/StoreNotes'),{recursive:true});
 for(const [surface,content] of Object.entries(files)) writeFileSync(join(root,`Config/StoreNotes/${surface}.md`),content);
 git('add','Config');
 git('-c','user.name=Test','-c','user.email=test@example.com','commit','-qm','Store notes','--allow-empty');
 return {root,git,source:git('rev-parse','HEAD')};
}

test('Stable store notes are trimmed per surface and frozen to the source, not HEAD or the worktree',t=>{
 const {root,git,source}=storeNotesRepo(t,{ios:'\n  - Personalised dictation.\n','mac-direct':'- Mac improvements.\n'});
 writeFileSync(join(root,'Config/StoreNotes/ios.md'),'Later committed notes');
 git('add','Config/StoreNotes/ios.md');
 git('-c','user.name=Test','-c','user.email=test@example.com','commit','-qm','Later notes');
 writeFileSync(join(root,'Config/StoreNotes/ios.md'),'Uncommitted notes');
 for(const [surface,expected] of [['ios','- Personalised dictation.'],['mac-direct','- Mac improvements.']]) {
  const notes=storeNotesFor({train:'stable',source,surface,notes:'Generated notes'},git);
  assert.equal(notes,expected);
 }
});

test('missing or blank Stable store notes preserve generated notes and their existing truncation',t=>{
 for(const files of [{},{ios:' \n\t '}]) {
  const {git,source}=storeNotesRepo(t,files);
  for(const notes of ['Generated notes','x'.repeat(4100)]) {
   assert.equal(storeNotesFor({train:'stable',source,surface:'ios',notes},git),
    notes.length<=4000 ? notes : notes.slice(0,3900)+'\nFull release notes are available in the app.');
  }
 }
});

test('Stable accepts 4,000 trimmed characters, rejects longer overrides, and Alpha never reads them',t=>{
 for(const length of [4000,4001]) {
  const {git,source}=storeNotesRepo(t,{ios:`\n${'x'.repeat(length)}\n`});
  const input={train:'stable',source,surface:'ios',notes:'Generated notes'};
  if(length===4000) assert.equal(storeNotesFor(input,git),'x'.repeat(length));
  else assert.throws(()=>storeNotesFor(input,git),/Config\/StoreNotes\/ios.md.*4,000.*4001/);
  const noGit=()=>{throw Error('Alpha must not read store notes');};
  assert.equal(storeNotesFor({...input,train:'alpha'},noGit),'Generated notes');
  const notes='x'.repeat(4100);
  assert.equal(storeNotesFor({...input,train:'alpha',notes},noGit),notes.slice(0,3900)+'\nFull release notes are available in the app.');
 }
 assert.throws(()=>storeNotesFor({train:'stable',source,surface:'ios',notes:''},()=>{throw Error('Git failed');}),/Git failed/);
});

test('manifest rejects changed frozen notes and moving source refs',()=>{
 const entry={version:'3.2.0',build:'1001',baseline:prior,notes:'Frozen',notesHash:digest('Frozen'),storeNotes:'Short',storeNotesHash:digest('Short')};
 const m={schema:1,train:'stable',tag:'stable-candidate-1',source,ordinal:1,dependenciesHash:digest('lock'),build:'202609091400',surfaces:Object.fromEntries(['mac-direct','mac-store','ios'].map(s=>[s,{...entry}]))};
 m.surfaces['mac-direct'].build=m.build;
 assert.equal(validateManifest(m),m); m.surfaces.ios.notes='Later change';assert.throws(()=>validateManifest(m),/hash/);
 m.surfaces.ios.notes='Frozen';m.source='main';assert.throws(()=>validateManifest(m),/immutable/);
});
test('Stable freezes retired surfaces only for Alpha sources that still validate them',()=>{
 assert.deepEqual(frozenSurfaces(null),['mac-direct','ios']);
 assert.deepEqual(frozenSurfaces({surfaces:{'mac-direct':{},ios:{}}}),['mac-direct','ios']);
 assert.deepEqual(frozenSurfaces({surfaces:{'mac-direct':{},'mac-store':{},ios:{}}}),['mac-direct','ios','mac-store']);
 const entry={version:'3.2.0',build:'1000.0.2',baseline:prior,notes:'Frozen',notesHash:digest('Frozen'),storeNotes:'Short',storeNotesHash:digest('Short')};
 const m={schema:1,train:'stable',tag:'stable-candidate-2',source,ordinal:2,dependenciesHash:digest('lock'),build:'202609091400',surfaces:{'mac-direct':{...entry,build:'202609091400'},ios:{...entry}}};
 assert.equal(validateManifest(m),m);
 m.surfaces['mac-store']={...entry,notes:'Changed',retired:true};
 assert.throws(()=>validateManifest(m),/mac-store/);
});
test('Stable direct Mac publishes independently of an unverified Apple candidate',()=>{
 const m={source,surfaces:{'mac-direct':{build:'1',notesHash:'m'},ios:{build:'2',notesHash:'i'}}};
 const mac={status:'verified',source,build:'1',notesHash:'m'}, ios={status:'verified',source,build:'2',notesHash:'i'};
 assert.deepEqual(stablePublicationSurfaces(m,{'mac-direct':mac,ios}),['mac-direct','ios']);
 assert.deepEqual(stablePublicationSurfaces(m,{'mac-direct':mac}),['mac-direct']);
 assert.deepEqual(stablePublicationSurfaces(m,{'mac-direct':mac,ios:{...ios,status:'invalid'}}),['mac-direct']);
 assert.throws(()=>stablePublicationSurfaces(m,{ios}),/mac-direct/);
 assert.throws(()=>stablePublicationSurfaces(m,{'mac-direct':{...mac,status:'invalid'},ios}),/mac-direct/);
 assert.throws(()=>stablePublicationSurfaces(m,{'mac-direct':mac,ios:{...ios,build:'3'}}),/does not match/);
});
test('iOS-only scope requires the matching iOS receipt and excludes even verified Mac receipts',()=>{
 const m={train:'stable',publicationScope:'ios-only',source,surfaces:{'mac-direct':{build:'1',notesHash:'m'},ios:{build:'2',notesHash:'i'}}};
 const ios={status:'verified',source,build:'2',notesHash:'i'};
 assert.deepEqual(publicationSurfaces(m),['ios']);
 assert.deepEqual(stablePublicationSurfaces(m,{ios,'mac-direct':{status:'verified',source,build:'1',notesHash:'m'}}),['ios']);
 assert.throws(()=>stablePublicationSurfaces(m,{}),/Candidate not verified: ios/);
 assert.throws(()=>stablePublicationSurfaces(m,{ios:{...ios,status:'processing'}}),/Candidate not verified: ios/);
 assert.throws(()=>stablePublicationSurfaces(m,{ios:{...ios,source:prior}}),/does not match/);
 assert.throws(()=>publicationSurfaces({...m,publicationScope:'mac-only'}),/scope/);
 assert.throws(()=>publicationSurfaces({...m,train:'alpha'}),/scope/);
});
test('scope changes the approval hash and cannot carry desktop qualification into iOS-only',()=>{
 const entry={version:'3.2.0',build:'1000.0.2',baseline:prior,notes:'Frozen',notesHash:digest('Frozen'),storeNotes:'Short',storeNotesHash:digest('Short')};
 const m={schema:1,train:'stable',publicationScope:'ios-only',tag:'stable-candidate-2',source,ordinal:2,dependenciesHash:digest('lock'),build:'202609091400',surfaces:{'mac-direct':{...entry,build:'202609091400'},ios:{...entry}}};
 assert.equal(validateManifest(m),m);
 assert.notEqual(digest(JSON.stringify(m)),digest(JSON.stringify({...m,publicationScope:'all'})));
 assert.throws(()=>validateManifest({...m,desktopQualification:1}),/desktop qualification/);
});
test('allocation advances despite same minute retries and never uses Alpha ordinal for Stable',()=>{
 const old={train:'alpha',ordinal:42,build:'202609091400'};
 const next=nextAllocation([old],'alpha',Date.parse('2026-09-09T14:00:01Z'));
 assert.equal(next.ordinal,43);assert.equal(next.build,'202609091401');
 assert.equal(nextAllocation([old],'stable').ordinal,1);
 assert.equal(canAdvance(old,{build:'202609091359'}),false);
});
test('Alpha notes do not replace siblings or Stable notes with the same version',()=>{
 const entries=[{platform:'mac',version:'3.2.0',train:'stable'},...[1,2].map(build=>({platform:'mac',version:'3.2.0',train:'alpha',build:String(build)}))];
 assert.equal(mergeEntries(entries,[]).length,3);
 assert.equal(mergeEntries(entries,[{...entries[1],markdown:'updated'}]).length,3);
 assert.throws(()=>mergeEntries([],[{platform:'ios',version:'3.2.0',train:'alpha'}]),/build/);
});
test('cumulative notes remove paired reverts, preserve reverts of published behaviour and platform scope',()=>{
 const added={sha:source,subject:'feat(mac): transient feature',body:''};
 const revert={sha:'c'.repeat(40),subject:'revert: remove transient feature',body:`This reverts commit ${source}.`};
 assert.equal(effectiveCommits([added,revert]).length,0);
 assert.equal(effectiveCommits([revert]).length,1);
 const notes=notesFor([added,{sha:prior,subject:'fix(ios): keyboard',body:''},{sha:'d'.repeat(40),subject:'fix: shared credentials',body:''}],'mac');
 assert.match(notes,/shared credentials/);assert.doesNotMatch(notes,/keyboard/);
});

test('reverting a revert restores the original release note',()=>{
 const original={sha:source,subject:'feat(mac): restored feature',body:''};
 const revert={sha:prior,subject:'revert: feature',body:`This reverts commit ${source}.`};
 const restored={sha:'c'.repeat(40),subject:'revert: restore feature',body:`This reverts commit ${prior}.`};
 assert.deepEqual(effectiveCommits([original,revert,restored]),[original]);
});

test('cumulative platform notes respect legacy bracket tags',()=>{
 const notes=notesFor([{sha:source,subject:'fix: [ios] keyboard handoff',body:''},
  {sha:prior,subject:'fix: [mac] desktop capture',body:''}],'mac');
 assert.doesNotMatch(notes,/keyboard handoff/);assert.match(notes,/desktop capture/);
});

test('an iOS Alpha update stays separate from ordinary Alpha and Stable',()=>{
 const marker={alphaIOSOnly:true};
 assert.deepEqual(publicationSurfaces({train:'alpha',...marker}),['ios']);
 assert.deepEqual(publicationSurfaces({train:'alpha'}),['mac-direct','ios']);
 assert.throws(()=>publicationSurfaces({train:'stable',...marker}),/iOS-only Alpha scope/);
 assert.throws(()=>publicationSurfaces({train:'alpha',publicationScope:'all',...marker}),/iOS-only Alpha scope/);
 assert.throws(()=>validateManifest({schema:1,train:'alpha',desktopQualification:1,...marker}),/desktop qualification/);
});
