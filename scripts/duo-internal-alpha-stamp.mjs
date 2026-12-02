import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const [source, version, build, record] = process.argv.slice(2);
const { buildCatalogue, catalogueEntry, mergeEntries } = await import(
  pathToFileURL(resolve('scripts/release-notes-catalogue-lib.mjs')).href
);
const entry = catalogueEntry({
  platform: 'ios', train: 'alpha', version, build, tag: 'internal-duo',
  markdown: [
    '## Please test',
    'Record, transcribe and edit a transcript while folding and unfolding iPhone Duo. Check that one recording is saved, edits survive, the keyboard remains usable, and copy and share work.',
    'With a configured Soniox key, dictate a sentence using Soniox Real-time v6, then read it aloud twice using a Soniox voice.',
  ].join('\n\n'),
});
const path = 'Sources/SpeakCore/Resources/ReleaseNotes.json';
const existing = JSON.parse(readFileSync(path, 'utf8')).entries;
const notesHash = createHash('sha256').update(entry.markdown).digest('hex');
writeFileSync(record, JSON.stringify({ train: 'alpha', source, surfaces: { ios: { version, build, notesHash } } }), { flag: 'wx' });
writeFileSync(path, JSON.stringify(buildCatalogue({ entries: mergeEntries(existing, [entry]) }), null, 2) + '\n');
