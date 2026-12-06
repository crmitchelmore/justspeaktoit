import { MAX_ISSUE_URL_LENGTH, formatResultsIssue, newIssueUrl, restoreCurrentAnswers } from './results-format.js';

const STORAGE_KEY = 'jsti-manual-qa-v1';
const data = JSON.parse(document.getElementById('qa-data').textContent);
const itemsById = Object.fromEntries(data.items.map(item => [item.id, item]));
const progress = document.getElementById('qa-progress');
const progressBar = document.getElementById('qa-progress-bar');
const status = document.getElementById('qa-status');
const submit = document.getElementById('qa-submit');
const copy = document.getElementById('qa-copy');

function load() {
  try {
    const saved = JSON.parse(localStorage.getItem(STORAGE_KEY) || '{}');
    return restoreCurrentAnswers(saved.answers, itemsById);
  } catch {
    return {};
  }
}

let answers = load();
// Failure-note drafts stay in this visit, separate from selected results.
const failureDrafts = new Map();

function save() {
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify({ answers: restoreCurrentAnswers(answers, itemsById) }));
  } catch {
    status.textContent = 'Could not save answers on this device; submit before leaving the page.';
  }
}

function results() {
  return data.items.filter(item => answers[item.id]).map(item => {
    const answer = answers[item.id];
    if (item.kind === 'decision') return { id: item.id, choice: answer.choice };
    const note = answer.result === 'fail' ? (answer.note || '').trim() : '';
    return { id: item.id, result: answer.result, ...(note ? { note } : {}),
      ...(answer.observedBuild ? { observedBuild: answer.observedBuild } : {}) };
  });
}

function render() {
  const answered = data.items.filter(item => answers[item.id]).length;
  const core = data.items.filter(item => item.core);
  const coreAnswered = core.filter(item => answers[item.id]).length;
  const remaining = core.filter(item => !answers[item.id]).reduce((sum, item) => sum + item.minutes, 0);
  const optional = answered - coreAnswered;
  progress.textContent = `${coreAnswered} of ${core.length} core answered · ~${remaining} min left`
    + (optional ? ` · ${optional} optional` : '');
  progressBar.value = coreAnswered;
  submit.disabled = answered === 0;
  copy.disabled = answered === 0;
  submit.textContent = answered ? `Submit ${answered} result${answered === 1 ? '' : 's'}` : 'Submit results';
  for (const article of document.querySelectorAll('.qa-item')) {
    const answer = answers[article.dataset.id];
    article.classList.toggle('is-answered', Boolean(answer));
    const note = article.querySelector('.qa-note');
    if (note) note.hidden = answer?.result !== 'fail';
  }
}

function restore() {
  for (const [id, answer] of Object.entries(answers)) {
    const value = answer.result || answer.choice;
    const input = document.querySelector(`input[name="result-${CSS.escape(id)}"][value="${CSS.escape(value)}"]`);
    if (input) input.checked = true;
    const note = document.getElementById(`note-${id}`);
    if (note && answer.note) note.value = answer.note;
  }
}

// Arrow keys change the checked radio as focus moves through a group, so only a
// pointer choice of Fail may move focus to the note; otherwise keyboard and
// screen reader users would be pulled out of the group before reaching Skip.
let pointerChoice = false;
document.addEventListener('pointerdown', () => { pointerChoice = true; }, true);
document.addEventListener('keydown', () => { pointerChoice = false; }, true);

document.addEventListener('change', event => {
  const input = event.target;
  if (!(input instanceof HTMLInputElement) || !input.name.startsWith('result-')) return;
  const id = input.name.slice('result-'.length);
  const item = itemsById[id];
  if (!item) return;
  const observedBuild = document.getElementById(`build-${id}`)?.value.trim();
  if (item.testflightBuild && (item.testflightBuild === 'pending' || observedBuild !== item.testflightBuild)) return;
  answers[id] = item.kind === 'decision' ? { choice: input.value } : { result: input.value, note: answers[id]?.note || '' };
  if (observedBuild) {
    answers[id].observedBuild = observedBuild;
    const draft = failureDrafts.get(id);
    if (input.value === 'fail' && draft?.build === observedBuild) {
      answers[id].note = draft.note;
      document.getElementById(`note-${id}`).value = draft.note;
    }
  }
  save();
  render();
  if (input.value === 'fail' && pointerChoice) document.getElementById(`note-${id}`)?.focus();
});

document.addEventListener('input', event => {
  const area = event.target;
  if (area instanceof HTMLInputElement && area.dataset.buildFor) {
    const id = area.dataset.buildFor;
    const choices = area.closest('.qa-item').querySelector('.qa-choices');
    choices.disabled = area.value.trim() !== itemsById[id].testflightBuild;
    if (choices.disabled && answers[id]) {
      delete answers[id];
      document.getElementById(`note-${id}`).value = '';
      for (const radio of choices.querySelectorAll('input')) radio.checked = false;
      save();
      render();
    }
    return;
  }
  if (!(area instanceof HTMLTextAreaElement) || !area.id.startsWith('note-')) return;
  const id = area.id.slice('note-'.length);
  if (answers[id]) {
    answers[id].note = area.value;
    if (answers[id].observedBuild) failureDrafts.set(id, { build: answers[id].observedBuild, note: area.value });
    save();
  }
});

function issue(compact = false) {
  return formatResultsIssue({
    catalogue: data.catalogue, results: results(), items: itemsById, date: new Date().toISOString().slice(0, 10), compact,
  });
}

async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    return false;
  }
}

submit.addEventListener('click', async () => {
  const report = issue();
  const url = [newIssueUrl(report), newIssueUrl(issue(true))].find(candidate => candidate.length <= MAX_ISSUE_URL_LENGTH);
  if (url) {
    window.open(url, '_blank', 'noopener');
    status.textContent = 'Opened GitHub with your results. Press "Submit new issue" there to finish.';
    return;
  }
  // Start the copy and open the tab within the tap so Safari keeps both allowed.
  const copying = copyText(report.body);
  window.open(newIssueUrl({ title: report.title, body: 'Replace this text by pasting the copied manual QA results.' }), '_blank', 'noopener');
  const copied = await copying;
  status.textContent = copied
    ? 'Results were too long for a link, so they are on your clipboard. Replace the issue text with a paste, then submit.'
    : 'Results were too long for a link and could not be copied automatically. Use Copy results, then paste into the issue.';
});

copy.addEventListener('click', async () => {
  const report = issue();
  status.textContent = await copyText(`${report.title}\n\n${report.body}`)
    ? 'Results copied. Paste them into a new issue labelled manual-qa-results.'
    : 'Copy failed. Your browser blocked clipboard access.';
});

document.getElementById('qa-clear').addEventListener('click', () => {
  if (!window.confirm('Clear every answer saved on this device?')) return;
  answers = {};
  failureDrafts.clear();
  save();
  for (const field of document.querySelectorAll('input[data-build-for]')) {
    field.value = '';
    field.closest('.qa-item').querySelector('.qa-choices').disabled = true;
  }
  for (const input of document.querySelectorAll('input[name^="result-"]')) input.checked = false;
  for (const area of document.querySelectorAll('.qa-note textarea')) area.value = '';
  status.textContent = 'Answers cleared.';
  render();
});

restore();
render();
