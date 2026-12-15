import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const page = readFileSync(new URL('../../JustSpeakKeyboard/KeyboardWebAudioCapture.swift', import.meta.url), 'utf8');
const script = page.split('<script>')[1].split('</script>')[0];

// Exercise the actual bundled page against synthetic PCM. No audio device,
// keyboard document or live permission is used by this test.
function capture({ denied = false } = {}) {
    let opens = 0, stops = 0, node;
    const messages = [];
    const listeners = {};
    const track = { stop() { stops++; } };
    const stream = { getTracks: () => [track], getAudioTracks: () => [track] };
    class FakeContext {
        sampleRate = 16000;
        async resume() {}
        async close() {}
        createMediaStreamSource() { return { connect() {}, disconnect() {} }; }
        createScriptProcessor() {
            node = { connect() {}, disconnect() {} };
            return node;
        }
    }
    const context = vm.createContext({
        window: { addEventListener(type, handler) { listeners[type] = handler; } },
        AudioContext: FakeContext,
        navigator: { mediaDevices: { async getUserMedia() {
            opens++;
            if (denied) throw Error('permission denied');
            return stream;
        } } },
        webkit: { messageHandlers: { jsti: { postMessage(event) { messages.push(event); } } } },
        btoa, setTimeout, clearTimeout,
    });
    vm.runInContext(script, context);
    return {
        start: context.jstiStart, stop: context.jstiStop, listeners, messages, track,
        opens: () => opens, stops: () => stops,
        buffer: () => node?.onaudioprocess?.({ inputBuffer: { getChannelData: () => [-1, 0, 1] } }),
    };
}

test('a page alone never opens the mic, a run owns the tail, and a stale Stop is inert', async () => {
    const mic = capture();
    assert.equal(mic.opens(), 0);
    await mic.start('A', false);
    await mic.start('stale', false);
    await mic.stop('old');
    assert.equal(mic.opens(), 1);
    assert.equal(mic.stops(), 0);
    const stopping = mic.stop('A');
    mic.buffer();
    await stopping;
    mic.buffer();
    assert.equal(mic.stops(), 1);
    assert.deepEqual(mic.messages.map(m => m.type), ['started', 'pcm', 'stopped']);
    assert.ok(mic.messages.every(m => m.id === 'A'));
    assert.deepEqual([...Buffer.from(mic.messages[1].data, 'base64')], [0, 128, 0, 0, 255, 127]);
});

test('a denied request sends one generic failure and no audio', async () => {
    const mic = capture({ denied: true });
    await mic.start('B', true);
    assert.deepEqual(mic.messages.map(m => m.type), ['error']);
    assert.equal(mic.messages[0].message, undefined);
});

test('hiding the keyboard or losing the input stops capture without reopening it', async () => {
    for (const event of ['pagehide', 'onmute', 'onended']) {
        const mic = capture();
        await mic.start('C', false);
        if (event === 'pagehide') mic.listeners.pagehide();
        else mic.track[event]();
        mic.buffer();
        assert.equal(mic.opens(), 1);
        assert.equal(mic.stops(), 1);
        assert.deepEqual(mic.messages.map(m => m.type), ['started', 'error']);
    }
});
