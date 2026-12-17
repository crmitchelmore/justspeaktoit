// Shared by the browser checklist and the results workflow, so it must stay dependency-free.
export const RESULTS_FORMAT = 1;
export const RESULTS_FENCE = 'manual-qa-results';
export const RESULTS_LABEL = 'manual-qa-results';
export const REPOSITORY = 'crmitchelmore/justspeaktoit';
export const MAX_NOTE_LENGTH = 2000;
export const MAX_ISSUE_URL_LENGTH = 7500;

// IDs are kebab-case. A leading dash repeats the previous ID's first
// component within this list, independent of the catalogue's order or age.
function compactIds(entries) {
  let prefix = '';
  return entries.map(({ id, observedBuild }) => {
    const short = id.startsWith(`${prefix}-`) ? id.slice(prefix.length) : id;
    prefix = id.split('-', 1)[0];
    return observedBuild ? `${short}@${observedBuild.replace(' (', '+').replace(')', '')}` : short;
  }).join(' ');
}

export function encodeResultsBlock(catalogue, results, compact = false) {
  const block = { format: RESULTS_FORMAT, catalogue, results };
  if (compact) {
    block.results = results.filter(entry => !(entry.result === 'pass' || entry.result === 'skip') || entry.note);
    for (const kind of ['pass', 'skip']) {
      const ids = compactIds(results.filter(entry => entry.result === kind && !entry.note));
      if (ids) block[kind] = ids;
    }
  }
  // Backticks would let a note close the fence, so encode them inside the JSON.
  const json = JSON.stringify(block).replace(/`/g, '\\u0060');
  return `\`\`\`${RESULTS_FENCE}\n${json}\n\`\`\``;
}

export function restoreCurrentAnswers(answers, items) {
  return Object.fromEntries(Object.entries(answers || {}).filter(([id, answer]) =>
    Object.hasOwn(items, id) && answer && !items[id].testflightBuild));
}

function quote(text) {
  return text.split(/\r?\n/).map(line => `> ${line}`).join('\n');
}

// results: [{ id, result: 'pass'|'fail'|'skip', note? } | { id, choice }]
// items: catalogue items keyed by id, used only for human-readable titles.
// In compact links, keep the human-readable failure notes and encode every
// decision once in the results block so a full checklist still fits.
export function formatResultsIssue({ catalogue, results, items, date, compact = false }) {
  const count = kind => results.filter(entry => entry.result === kind).length;
  const decisions = results.filter(entry => entry.choice !== undefined).length;
  const summary = [`${count('pass')} pass`, `${count('fail')} fail`, `${count('skip')} skip`];
  if (decisions) summary.push(`${decisions} decision${decisions === 1 ? '' : 's'}`);
  const title = `Manual QA results ${date} (${summary.join(', ')})`;
  const lines = ['Submitted from https://just-speak-to-it.thinkplay.chatgpt.site/qa.', ''];
  for (const entry of results) {
    const item = items[entry.id] || {};
    const reference = item.issues?.length ? ` (${item.issues.map(issue => `#${issue}`).join(', ')})` : '';
    if (entry.choice !== undefined) {
      if (compact) continue;
      const option = (item.options || []).find(candidate => candidate.id === entry.choice);
      lines.push(`- **Decision** ${item.title || entry.id}${reference}: ${option ? option.label : entry.choice}`);
    } else if (!compact || entry.result === 'fail') {
      lines.push(`- **${entry.result.toUpperCase()}** ${item.title || entry.id}${reference}`);
      if (entry.note) lines.push('', quote(entry.note), '');
    }
  }
  if (compact) lines.push('The results data below includes passes, skips and decisions.');
  lines.push('', '<!-- Results data: do not edit. -->', encodeResultsBlock(catalogue, results, compact));
  return { title, body: lines.join('\n') };
}

export function newIssueUrl({ title, body }) {
  const query = new URLSearchParams({ labels: RESULTS_LABEL, title, body });
  return `https://github.com/${REPOSITORY}/issues/new?${query}`;
}
