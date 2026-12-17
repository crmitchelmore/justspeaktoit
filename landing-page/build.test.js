import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { appendFile, cp, mkdtemp, readdir, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { renderPage } from './chrome.mjs';
import { renderStylesheet, styleSections } from './stylesheet.mjs';

const source = fileURLToPath(new URL('.', import.meta.url));

test('deployed styles and clip script get new URLs only when their content changes', async t => {
  const directory = await mkdtemp(path.join(tmpdir(), 'speak-website-build-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const fixture = path.join(directory, 'site');
  await cp(source, fixture, {
    recursive: true,
    filter: filename => !['dist', 'node_modules'].includes(path.relative(source, filename).split(path.sep)[0]),
  });
  await cp(path.join(source, '../Docs/manual-checks.yml'), path.join(directory, 'Docs/manual-checks.yml'));
  const fixtureStylesheet = (await import(pathToFileURL(path.join(fixture, 'stylesheet.mjs')).href)).renderStylesheet;
  const build = async () => {
    execFileSync(process.execPath, [path.join(fixture, 'build.mjs')]);
    const html = await readFile(path.join(fixture, 'dist/index.html'), 'utf8');
    const stylesheet = html.match(/href="\/(site\.[a-f0-9]{12}\.css)"/)?.[1];
    assert.ok(stylesheet, 'Production HTML must reference a fingerprinted stylesheet');
    assert.ok(!html.includes('href="/site.css"'), 'Do not reuse the stale stylesheet URL');
    assert.equal(await readFile(path.join(fixture, 'dist', stylesheet), 'utf8'),
      await fixtureStylesheet(), 'The referenced asset must contain current CSS');
    assert.equal((html.match(/class="brand-wordmark"/g) || []).length, 2, 'Only the existing header/footer wordmarks are accented');
    assert.deepEqual(await readFile(path.join(fixture, 'dist/images/wordmark-white-1.5x.jpg')),
      await readFile(path.join(fixture, 'images/wordmark-white-1.5x.jpg')), 'Preserve the HDR gain map byte-for-byte');
    const clips = html.match(/src="\/(clips\.[a-f0-9]{12}\.js)"/)?.[1];
    assert.ok(clips, 'Production HTML must reference fingerprinted clips script');
    assert.ok(!html.includes('src="/clips.js"'), 'Do not reuse a stale script URL');
    assert.deepEqual(await readFile(path.join(fixture, 'dist', clips)),
      await readFile(path.join(fixture, 'clips.js')), 'The deployed script must contain current clips.js');
    return { stylesheet, clips };
  };

  const first = await build();
  assert.deepEqual(await build(), first, 'Unchanged assets should reuse their cache entries');
  await appendFile(path.join(fixture, 'styles/footer.css'), '\n/* A new design revision. */\n');
  const next = await build();
  assert.notEqual(next.stylesheet, first.stylesheet, 'A design change must invalidate the old cached URL');
  assert.equal(next.clips, first.clips, 'A CSS change should not invalidate the script');
  await appendFile(path.join(fixture, 'clips.js'), '\n// A new script revision.\n');
  const last = await build();
  assert.notEqual(last.clips, next.clips, 'A script change must invalidate the old script URL');
  assert.equal(last.stylesheet, next.stylesheet, 'A script change should not invalidate CSS');
});


test('the stylesheet publishes every section file once, in cascade order', async () => {
  const files = (await readdir(path.join(source, 'styles'))).filter(name => name.endsWith('.css'));
  assert.deepEqual([...files].sort(), styleSections.map(name => `${name}.css`).sort(),
    'Every file in styles/ is listed in stylesheet.mjs, so none is silently dropped');
  const css = await renderStylesheet();
  let cursor = 0;
  for (const name of styleSections) {
    const section = await readFile(path.join(source, 'styles', `${name}.css`), 'utf8');
    assert.equal(css.indexOf(section, cursor), cursor, `${name}.css follows the previous section`);
    cursor += section.length + 1;
  }
  assert.equal(cursor - 1, css.length);
});


// Read nested CSS blocks by their actual brace boundaries, not comments or EOF.
function cssBlock(css, prelude) {
  const start = css.indexOf(prelude);
  assert.notEqual(start, -1, `Missing CSS rule: ${prelude}`);
  const opening = css.indexOf('{', start + prelude.length);
  let depth = 1;
  for (let i = opening + 1; i < css.length; i += 1) {
    if (css[i] === '{') depth += 1;
    if (css[i] === '}' && --depth === 0) return css.slice(opening + 1, i);
  }
  assert.fail(`Unclosed CSS rule: ${prelude}`);
}

test('HDR wordmarks are narrowly gated and retain readable fallbacks', async () => {
  const css = await renderStylesheet();
  const media = cssBlock(css, '@media screen and (dynamic-range: high) and (prefers-color-scheme: dark) and (forced-colors: none)');
  const supports = cssBlock(media, '@supports ((background-clip: text) or (-webkit-background-clip: text))');
  const wordmark = cssBlock(supports, '.brand-wordmark ');
  assert.match(wordmark, /background-color: var\(--text\)/);
  assert.match(wordmark, /background-image: url\("\/images\/wordmark-white-1\.5x\.jpg"\)/);
  assert.match(wordmark, /padding: \.12em \.08em/);
  assert.match(wordmark, /background-clip: text/);
  assert.match(wordmark, /-webkit-text-fill-color: transparent/);
  const selection = cssBlock(supports, '.brand-wordmark::selection');
  assert.match(selection, /background: Highlight/);
  assert.match(selection, /color: HighlightText/);
  assert.match(selection, /-webkit-text-fill-color: HighlightText/);
  const fallbackMedia = cssBlock(css, '@media print, (forced-colors: active)');
  const fallback = cssBlock(fallbackMedia, '.brand-wordmark ');
  assert.match(fallback, /background: none/);
  assert.match(fallback, /color: inherit/);
  assert.match(fallback, /-webkit-text-fill-color: currentColor/);
  // Assert every selector inside the HDR gates, so hero/body rules cannot slip in.
  assert.deepEqual([...supports.matchAll(/([^{}]+)\{/g)].map(match => match[1].trim()),
    ['.brand-wordmark', '.brand-wordmark::selection']);
});

test('every clip on the page ships narrated light and dark variants with posters and captions', async () => {
  const html = await renderPage('index.html');
  const names = [...html.matchAll(/data-clip="([a-z]+)"/g)].map(match => match[1]);
  assert.ok(names.length >= 2, 'The Mac hero and iPhone clips are on the page');
  for (const name of names) {
    for (const variant of ['light', 'dark']) {
      for (const suffix of ['.mp4', '.webm', '-poster.webp']) {
        await readFile(path.join(source, 'images/clips', `${name}-${variant}${suffix}`));
      }
      assert.ok(html.includes(`/images/clips/${name}-${variant}.webm`), `${name} offers its ${variant} WebM`);
    }
    assert.match(await readFile(path.join(source, 'images/clips', `${name}.en.vtt`), 'utf8'), /^WEBVTT/);
  }
  const videos = html.match(/<video class="clip-video"[^>]*>/g);
  assert.ok(videos.every(tag => tag.includes('preload="none"') && !/\bautoplay\b/.test(tag)), 'Clips never preload or autoplay');
});

test('all device downloads live in the single #get download section', async () => {
  const html = await renderPage('index.html');
  const match = html.match(/<section\b[^>]*\bid="get"[^>]*>([\s\S]*?)<\/section>/);
  assert.ok(match, 'The unified #get download section exists');
  const downloadSection = match[1];
  for (const href of [
    '/download/mac',
    '/download/mac-intel',
    'https://apps.apple.com/app/just-speak-to-it/id6758528955',
    '/linux/flatpak',
    '/alpha/download/windows-x64',
    '/alpha/download/windows-arm64',
  ]) {
    assert.ok(downloadSection.includes(`href="${href}"`), `#get includes ${href}`);
  }
  const outside = html.slice(0, match.index) + html.slice(match.index + match[0].length);
  assert.doesNotMatch(outside, /data-auto-mac-download|href="\/(download\/mac|linux\/flatpak|alpha\/download\/windows)/,
    'Device download links are not duplicated outside #get');
});

test('the MAI guide pins the proxy script it tells people to download', async () => {
  const { createHash } = await import('node:crypto');
  const script = await readFile(new URL('../scripts/azure-speech-proxy.py', import.meta.url));
  const digest = createHash('sha256').update(script).digest('hex');
  const guide = await renderPage('mai.html');
  const doc = await readFile(new URL('../Docs/azure-speech.md', import.meta.url), 'utf8');
  const pins = text => [...text.matchAll(/justspeaktoit\/([0-9a-f]{40})\/scripts\/azure-speech-proxy\.py/g)].map(m => m[1]);
  assert.ok(pins(guide).length >= 2 && new Set([...pins(guide), ...pins(doc)]).size === 1,
    'The page and Docs/azure-speech.md pin one commit');
  for (const [name, text] of [['mai.html', guide], ['Docs/azure-speech.md', doc]]) {
    assert.ok(text.includes(digest), `${name} lists the current proxy SHA-256; update the pinned commit and hash`);
  }
  // Shallow CI checkouts may not have the pinned commit; full clones (pre-pr) check its contents too.
  let pinned;
  try {
    pinned = execFileSync('git', ['show', `${pins(guide)[0]}:scripts/azure-speech-proxy.py`],
      { cwd: source, stdio: ['ignore', 'pipe', 'ignore'] });
  } catch {
    return;
  }
  assert.equal(createHash('sha256').update(pinned).digest('hex'), digest,
    'The pinned commit serves the current proxy script');
});
