import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { QA_URL } from '../scripts/alpha-testing-notes-lib.mjs';
import { catalogueItems, loadCatalogue, parseResults } from './qa/manual-checks.mjs';
import { renderQaPage } from './qa/render.mjs';
import { formatResultsIssue, newIssueUrl, restoreCurrentAnswers } from './qa/results-format.mjs';

const source = fileURLToPath(new URL('.', import.meta.url));
const catalogueSource = await readFile(new URL('../Docs/manual-checks.yml', import.meta.url), 'utf8');
const catalogue = loadCatalogue(catalogueSource);

test('the build publishes a noindex checklist rendered from the catalogue', async t => {
  const directory = await mkdtemp(path.join(tmpdir(), 'speak-website-qa-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const fixture = path.join(directory, 'site');
  await cp(source, fixture, {
    recursive: true,
    filter: filename => !['dist', 'node_modules'].includes(path.relative(source, filename).split(path.sep)[0]),
  });
  await cp(path.join(source, '../Docs/manual-checks.yml'), path.join(directory, 'Docs/manual-checks.yml'));
  execFileSync(process.execPath, [path.join(fixture, 'build.mjs')]);
  const html = await readFile(path.join(fixture, 'dist/qa/index.html'), 'utf8');
  assert.match(html, /<meta name="robots" content="noindex, nofollow">/);
  assert.match(html, /Core time by device/);
  const optionalBlocks = [...html.matchAll(/<details class="qa-optional">([\s\S]*?)<\/details>/g)].map(match => match[1]).join('');
  for (const item of Object.values(catalogueItems(catalogue))) {
    assert.equal(optionalBlocks.includes(`data-id="${item.id}"`), !item.core, `${item.id} is collapsed only when optional`);
  }
  assert.doesNotMatch(html, /<details class="qa-optional" open/);
  for (const item of Object.values(catalogueItems(catalogue))) assert.ok(html.includes(`data-id="${item.id}"`), item.id);
  const data = JSON.parse(html.match(/<script id="qa-data" type="application\/json">([^<]*)<\/script>/)[1]);
  assert.equal(data.catalogue, catalogue.hash);
  assert.doesNotMatch(html, /<script[^>]+src="https?:/, 'No third-party scripts');
  for (const asset of ['qa.js', 'qa.css', 'results-format.js']) {
    assert.ok((await readFile(path.join(fixture, 'dist/qa', asset), 'utf8')).length > 0, asset);
  }
  const script = await readFile(path.join(fixture, 'dist/qa/qa.js'), 'utf8');
  assert.match(script, /from '\.\/results-format\.js'/);
  const headers = await readFile(path.join(fixture, 'dist/_headers'), 'utf8');
  assert.match(headers, /\/qa\/\*\n {2}X-Robots-Tag: noindex, nofollow/);

  // A catalogue error must fail the build rather than publish a broken page.
  await writeFile(path.join(directory, 'Docs/manual-checks.yml'), 'version: 2\n');
  assert.throws(() => execFileSync(process.execPath, [path.join(fixture, 'build.mjs')], { stdio: 'pipe' }));
});

test('catalogue text is escaped in markup and embedded data', () => {
  const hostile = loadCatalogue(catalogueSource.replace(/title: "[^"]*"/, 'title: "<img src=x onerror=alert(1)> </script>"'));
  const html = renderQaPage(hostile);
  assert.ok(!html.includes('<img src=x'));
  assert.equal((html.match(/<\/script>/g) || []).length, 2, 'Only the two real script elements close');
  const linked = renderQaPage(loadCatalogue(catalogueSource.replace(/^( +expected: ).*$/m,
    (_, prefix) => prefix + JSON.stringify('See https://example.com/a?b=1&c="x" onclick=y, then javascript:alert(1).'))));
  assert.ok(linked.includes('<a href="https://example.com/a?b=1&amp;c=" target="_blank" rel="noopener">'));
  assert.ok(!linked.includes('href="javascript:'));
});

test('a submitted page produces an issue the workflow accepts', () => {
  const items = catalogueItems(catalogue);
  const results = Object.values(items).map((item, index) => (item.kind === 'decision'
    ? { id: item.id, choice: item.options.find(option => option.recommended).id }
    : index % 2 ? { id: item.id, result: 'fail', note: `Line one\nline \`two\` for ${item.id}` } : { id: item.id, result: 'pass' }));
  const issue = formatResultsIssue({ catalogue: catalogue.hash, results, items, date: '2026-11-04' });
  assert.match(issue.title, /^Manual QA results 2026-11-04 \(/);
  assert.ok(issue.body.startsWith(`Submitted from ${QA_URL}.`), 'QA results link back to the checklist in Alpha notes');
  const parsed = parseResults(issue.body, catalogue);
  const available = results.filter(entry => !items[entry.id].testflightBuild).length;
  assert.equal(parsed.results.length, available);
  assert.equal(parsed.stale, false);
  const url = new URL(newIssueUrl(issue));
  assert.equal(url.searchParams.get('labels'), 'manual-qa-results');
  assert.equal(url.searchParams.get('body'), issue.body);
  const passes = results.map(entry => (entry.choice ? entry : { id: entry.id, result: 'pass' }));
  const compact = formatResultsIssue({ catalogue: catalogue.hash, results: passes, items, date: '2026-11-04', compact: true });
  const parsedCompact = parseResults(compact.body, catalogue);
  assert.equal(parsedCompact.results.length, available);
  assert.deepEqual(parsedCompact.results.filter(row => row.option).map(row => [row.item.id, row.option.id]),
    passes.filter(entry => entry.choice).map(entry => [entry.id, entry.choice]));
  assert.ok(newIssueUrl(compact).length < 7500, 'A complete passing run fits in one link');
});

test('compact lists keep stable IDs across prefix changes and catalogue revisions', () => {
  const ids = ['mac-one', 'mac-two', 'iphone-one', 'iphone-two', 'iphone-three', 'mac-three'];
  const items = Object.fromEntries(ids.map(id => [id, { id, kind: 'check' }]));
  const results = ids.map((id, i) => ({ id, result: i < 4 ? 'pass' : 'skip' }));
  const { body } = formatResultsIssue({ catalogue: 'aaaaaaaaaaaa', results, items, compact: true });
  const reordered = { hash: 'bbbbbbbbbbbb', sessions: [{ items: Object.values(items).reverse() }] };
  const parsed = parseResults(body, reordered);
  assert.equal(parsed.stale, true);
  assert.deepEqual(parsed.results.map(({ item, result }) => ({ id: item.id, result })), results);
  assert.throws(() => parseResults(body.replace('iphone-three', '-three'), reordered), /unknown id/);
  assert.throws(() => parseResults(body.replace('mac-one -two', 'mac-one -one'), reordered), /duplicate id/);
  assert.throws(() => parseResults(body.replace('mac-one -two', 'mac-one -absent'), reordered), /unknown id/);
});

test('keyboard results require a fresh observation on the exact verified TestFlight build', () => {
  const verified = '3.9.999 (9000.5.1)';
  const checks = ['iphone-keyboard-connect', 'iphone-keyboard-v2', 'iphone-keyboard-other-apps', 'iphone-keyboard-background-repeat'];
  const withTarget = target => {
    const fixture = structuredClone(catalogue);
    const keyboardChecks = fixture.sessions.flatMap(session => session.items).filter(item => checks.includes(item.id));
    assert.equal(keyboardChecks.length, checks.length);
    for (const item of keyboardChecks) {
      assert.ok(item.testflightBuild);
      item.testflightBuild = target;
    }
    return fixture;
  };
  const pending = withTarget('pending');
  const released = withTarget(verified);
  const items = catalogueItems(released);
  const unchanged = Object.values(items).find(item => item.kind === 'check' && !item.testflightBuild).id;
  const ids = [...checks, unchanged];
  const legacy = Object.fromEntries(ids.map(id => [id, { result: 'pass' }]));
  assert.deepEqual(Object.keys(restoreCurrentAnswers(legacy, items)), [unchanged]);
  const saved = Object.fromEntries(ids.map(id => [id, { result: 'pass', observedBuild: verified }]));
  assert.deepEqual(Object.keys(restoreCurrentAnswers(saved, items)), [unchanged]);
  for (const compact of [false, true]) {
    const report = observedBuild => formatResultsIssue({ catalogue: catalogue.hash, items, compact,
      results: ids.map(id => ({ id, result: 'pass', ...(observedBuild && items[id].testflightBuild ? { observedBuild } : {}) })) });
    for (const [target, submitted] of [[pending, verified], [released, undefined], [released, '3.9.999 (9000.5.2)']]) {
      const previous = parseResults(report(submitted).body, target);
      assert.deepEqual(previous.results.map(entry => entry.item.id), [unchanged]);
      assert.deepEqual(previous.outdated.slice().sort(), [...checks].sort());
    }
    assert.deepEqual(parseResults(report(verified).body, released).results.map(entry => entry.item.id).sort(), [...ids].sort());
  }
});
