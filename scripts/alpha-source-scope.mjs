import { execFileSync } from 'node:child_process';

// GitHub can append a separate co-author paragraph to a squash commit. Git
// then sees only that paragraph as trailers. Ignore trailing attribution, but
// never turn a buried, malformed or repeated scope into ordinary publication.
export function alphaScopeFromMessage(message) {
    const lines = message.trimEnd().split(/\r?\n/);
    const declarations = lines.filter(line => /^\s*JSTI-Alpha-Scope\b/i.test(line));
    if (!declarations.length) return 'ordinary';

    while (/^Co-authored-by: [^<>]+ <[^<>\s]+@[^<>\s]+>$/i.test(lines.at(-1))) {
        lines.pop();
        while (lines.length && !lines.at(-1).trim()) lines.pop();
    }
    const trailers = execFileSync('git', ['--git-dir=/dev/null', 'interpret-trailers', '--parse'], {
        encoding: 'utf8',
        env: { ...process.env, GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_COUNT: '0' },
        input: lines.join('\n') + '\n',
    }).trim().toLowerCase().split('\n').filter(line => line.startsWith('jsti-alpha-scope:'));
    if (declarations.length === 1 && trailers.length === 1 && trailers[0] === 'jsti-alpha-scope: ios-only') {
        return 'ios-only';
    }
    throw Error('Expected exactly one JSTI-Alpha-Scope: ios-only commit trailer. Publication stopped.');
}
