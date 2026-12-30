import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { browserSpeechPieces, createTurnDetector, loadVoicePrefs, pickRecordingType, saveVoicePrefs, SILENCE_MS, Speaker, speakWithBrowser, VOICE_PAUSES } from './voice'

describe('pickRecordingType', () => {
  it('prefers WebM/Opus where the browser has it', () => {
    expect(pickRecordingType(() => true)).toBe('audio/webm;codecs=opus')
  })

  it('falls back to MP4 on Safari', () => {
    expect(pickRecordingType((t) => t === 'audio/mp4')).toBe('audio/mp4')
  })

  it('returns undefined when nothing is supported, so the browser default is used', () => {
    expect(pickRecordingType(() => false)).toBeUndefined()
  })

  it('treats a throwing check as unsupported', () => {
    expect(
      pickRecordingType((t) => {
        if (t.startsWith('audio/webm')) throw new Error('nope')
        return t === 'audio/ogg;codecs=opus'
      }),
    ).toBe('audio/ogg;codecs=opus')
  })
})

describe('createTurnDetector', () => {
  type Detect = ReturnType<typeof createTurnDetector>
  /** Feeds frames 20 ms apart; `level` may vary with time. Returns the last answer. */
  const frames = (detect: Detect, level: number | ((now: number) => number), from: number, to: number) => {
    let last: ReturnType<Detect> = 'listening'
    for (let now = from; now <= to; now += 20) last = detect(typeof level === 'number' ? level : level(now), now)
    return last
  }

  /** Talking: loud syllables with short dips between them, like real speech. */
  const talking = (peak: number) => (now: number) => (now % 200 < 140 ? peak : peak * 0.3)

  it('keeps listening through quiet before the first words, then gives up', () => {
    const detect = createTurnDetector({ silenceMs: 1000, threshold: 0.1, noSpeechMs: 5000 })
    expect(frames(detect, 0.01, 0, 4900)).toBe('listening')
    expect(frames(detect, 0.01, 4920, 5000)).toBe('no-speech')
  })

  it('finishes once they have been quiet long enough after speaking', () => {
    const detect = createTurnDetector({ silenceMs: 1000, threshold: 0.1 })
    expect(frames(detect, 0.01, 0, 300)).toBe('listening')
    expect(frames(detect, talking(0.5), 320, 700)).toBe('listening')
    expect(frames(detect, 0.02, 720, 1500)).toBe('listening')
    expect(frames(detect, 0.02, 1520, 1760)).toBe('finished')
  })

  it('waits a medium pause by default, longer than the old 0.8 seconds', () => {
    expect(SILENCE_MS).toBe(VOICE_PAUSES.medium)
    const detect = createTurnDetector({ threshold: 0.1 })
    frames(detect, 0.01, 0, 300)
    frames(detect, talking(0.5), 320, 700)
    expect(frames(detect, 0.02, 720, 720 + 1300)).toBe('listening')
    expect(frames(detect, 0.02, 2040, 2400)).toBe('finished')
  })

  it('never ends on its own with hold to talk', () => {
    const detect = createTurnDetector({ threshold: 0.1, noSpeechMs: 3000, handsFree: false })
    frames(detect, 0.01, 0, 300)
    frames(detect, talking(0.5), 320, 700)
    expect(frames(detect, 0.02, 720, 20_000)).toBe('listening')
  })

  it('hears a quick answer said the moment the microphone opens', () => {
    const detect = createTurnDetector({ silenceMs: 800, threshold: 0.12 })
    expect(frames(detect, 0.5, 0, 260)).toBe('listening')
    expect(frames(detect, 0.01, 280, 1000)).toBe('listening')
    expect(frames(detect, 0.01, 1020, 1200)).toBe('finished')
  })

  it('keeps going while they pause briefly between words', () => {
    const detect = createTurnDetector({ silenceMs: 1000, threshold: 0.1 })
    frames(detect, 0.01, 0, 300)
    frames(detect, talking(0.5), 320, 700)
    expect(frames(detect, 0.02, 720, 1500)).toBe('listening')
    expect(frames(detect, talking(0.4), 1520, 1900)).toBe('listening')
    expect(frames(detect, 0.02, 1920, 2800)).toBe('listening')
    expect(frames(detect, 0.02, 2820, 3000)).toBe('finished')
  })

  it('ignores a click too short to be talking, even after a stalled frame', () => {
    const detect = createTurnDetector({ silenceMs: 1000, threshold: 0.1, noSpeechMs: 3000 })
    frames(detect, 0.01, 0, 1000)
    frames(detect, 0.9, 1020, 1060)
    expect(detect(0.01, 1080)).toBe('listening')
    // A frame arrives late (the tab was busy), and it happens to be loud.
    expect(detect(0.9, 1500)).toBe('listening')
    expect(frames(detect, 0.01, 1520, 2980)).toBe('listening')
    expect(frames(detect, 0.01, 3000, 3100)).toBe('no-speech')
  })

  it('hears someone over a steady noisy room, and notices when they stop', () => {
    const detect = createTurnDetector({ silenceMs: 800, threshold: 0.12 })
    expect(frames(detect, 0.18, 0, 1000)).toBe('listening')
    expect(frames(detect, talking(0.6), 1020, 2000)).toBe('listening')
    expect(frames(detect, 0.18, 2020, 2700)).toBe('listening')
    expect(frames(detect, 0.18, 2720, 2900)).toBe('finished')
  })

  it('never cuts off a long answer, even one that starts the moment the microphone opens', () => {
    const detect = createTurnDetector({ silenceMs: 800, threshold: 0.12 })
    expect(frames(detect, talking(0.5), 0, 6000)).toBe('listening')
    expect(frames(detect, 0.01, 6020, 6700)).toBe('listening')
    expect(frames(detect, 0.01, 6720, 6900)).toBe('finished')
  })

  it('ends the turn soon after they stop, in random café noise', () => {
    let seed = 7
    const random = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648
    const noise = () => 0.1 + 0.16 * random()
    for (let trial = 0; trial < 20; trial += 1) {
      const detect = createTurnDetector({ silenceMs: 800, threshold: 0.12, noSpeechMs: 60_000 })
      expect(frames(detect, noise, 0, 2000)).toBe('listening')
      expect(frames(detect, talking(0.7), 2020, 4000)).toBe('listening')
      let ended = 0
      for (let now = 4020; now < 10_000 && !ended; now += 20) if (detect(noise(), now) === 'finished') ended = now
      expect(ended).toBeGreaterThan(4500)
      expect(ended).toBeLessThan(6000)
    }
  })

  it('isn’t fooled by noise that flickers up and down', () => {
    const detect = createTurnDetector({ silenceMs: 800, threshold: 0.12, noSpeechMs: 6000 })
    // A fan or a café: peaks swinging between 0.10 and 0.26 every frame.
    const noise = (now: number) => 0.1 + 0.16 * Math.abs(Math.sin(now * 1.7))
    expect(frames(detect, noise, 0, 1500)).toBe('listening')
    expect(frames(detect, talking(0.6), 1520, 3000)).toBe('listening')
    expect(frames(detect, noise, 3020, 3700)).toBe('listening')
    expect(frames(detect, noise, 3720, 3900)).toBe('finished')
  })
})

describe('Speaker sentence by sentence', () => {
  type Pending = { text: string; signal?: AbortSignal; resolve: () => void }
  let requests: Pending[]
  let started: number

  beforeEach(() => {
    requests = []
    started = 0
    vi.stubGlobal('fetch', vi.fn((_path: string, init: RequestInit) => new Promise<Response>((resolve, reject) => {
      const text = (JSON.parse(String(init.body)) as { text: string }).text
      init.signal?.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))
      requests.push({ text, signal: init.signal ?? undefined, resolve: () => resolve(new Response(new Uint8Array([1, 2, 3]), { headers: { 'Content-Type': 'audio/mpeg' } })) })
    })))
    class FakeContext {
      currentTime = 0
      destination = {}
      resume() { return Promise.resolve() }
      decodeAudioData() { return Promise.resolve({ duration: 2 }) }
      createBufferSource() {
        return { buffer: null, onended: null, connect() {}, start() { started += 1 }, stop() {} }
      }
    }
    vi.stubGlobal('AudioContext', FakeContext)
  })

  afterEach(() => {
    vi.unstubAllGlobals()
  })

  const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

  it('asks the voice server for one sentence at a time, in order, while the earlier ones play', async () => {
    const speaker = new Speaker('en-US')
    speaker.enqueueText('First sentence.', '/speech')
    speaker.enqueueText('Second sentence.', '/speech')
    speaker.enqueueText('Third sentence.', '/speech')
    await settle()
    expect(requests.map((r) => r.text)).toEqual(['First sentence.'])

    requests[0]!.resolve()
    await settle()
    expect(started).toBe(1)
    expect(speaker.speaking).toBe(true)
    expect(requests.map((r) => r.text)).toEqual(['First sentence.', 'Second sentence.'])

    requests[1]!.resolve()
    await settle()
    expect(started).toBe(2)
    expect(requests.map((r) => r.text)).toEqual(['First sentence.', 'Second sentence.', 'Third sentence.'])
  })

  it('makes a long reply only a little ahead of the listener, and carries on as it plays', async () => {
    const ended: Array<() => void> = []
    let context: { currentTime: number } | null = null
    class SlowContext {
      currentTime = 0
      destination = {}
      constructor() { context = this }
      resume() { return Promise.resolve() }
      decodeAudioData() { return Promise.resolve({ duration: 20 }) }
      createBufferSource() {
        const source = { buffer: null, onended: null as null | (() => void), connect() {}, start() { started += 1; ended.push(() => source.onended?.()) }, stop() {} }
        return source
      }
    }
    vi.stubGlobal('AudioContext', SlowContext)
    const speaker = new Speaker('en-US')
    for (let i = 1; i <= 8; i++) speaker.enqueueText(`Sentence ${i}.`, '/speech')
    for (let i = 0; i < 8; i++) { requests[i]?.resolve(); await settle(); await settle() }
    // Each sentence is 20 seconds. Once more than 30 seconds are waiting to play, nothing more is made.
    expect(started).toBe(3)
    expect(requests).toHaveLength(3)
    // The first sentence finishes: there is room again, so the next one is made and scheduled.
    context!.currentTime = 40
    ended.shift()!()
    await settle()
    expect(requests).toHaveLength(4)
    expect(requests[3]!.text).toBe('Sentence 4.')
    requests[3]!.resolve()
    await settle(); await settle()
    expect(started).toBe(4)
  })

  it('makes the next sentence behind one very long clip, so there is no gap after it', async () => {
    class LongContext {
      currentTime = 0
      destination = {}
      resume() { return Promise.resolve() }
      decodeAudioData() { return Promise.resolve({ duration: 45 }) }
      createBufferSource() { return { buffer: null, onended: null, connect() {}, start() { started += 1 }, stop() {} } }
    }
    vi.stubGlobal('AudioContext', LongContext)
    const speaker = new Speaker('en-US')
    for (let i = 1; i <= 4; i++) speaker.enqueueText(`Sentence ${i}.`, '/speech')
    requests[0]!.resolve()
    await settle(); await settle()
    expect(started).toBe(1)
    expect(requests).toHaveLength(2)
    requests[1]!.resolve()
    await settle(); await settle()
    expect(started).toBe(2)
    expect(requests).toHaveLength(3)
    requests[2]!.resolve()
    await settle(); await settle()
    // Well over 30 seconds are waiting now, so the fourth is not made yet.
    expect(started).toBe(3)
    expect(requests).toHaveLength(3)
  })

  it('cancels the sentence being made when stopped, and the next reply starts fresh', async () => {
    const speaker = new Speaker('en-US')
    speaker.enqueueText('Old reply.', '/speech')
    speaker.enqueueText('Old reply, part two.', '/speech')
    await settle()
    speaker.stop()
    expect(requests[0]!.signal?.aborted).toBe(true)

    speaker.enqueueText('New reply.', '/speech')
    await settle()
    expect(requests.map((r) => r.text)).toEqual(['Old reply.', 'New reply.'])
    requests[1]!.resolve()
    await settle()
    expect(started).toBe(1)
  })
})

describe('browser voice for long replies', () => {
  it('splits text into short pieces at sentence ends, keeping every word', () => {
    const text = Array.from({ length: 60 }, (_, i) => `Item ${i + 1} costs $1.000,50 today.`).join(' ')
    const pieces = browserSpeechPieces(text)
    expect(pieces.length).toBeGreaterThan(5)
    for (const piece of pieces) expect(piece.length).toBeLessThanOrEqual(220)
    expect(pieces.join(' ')).toBe(text)
    expect(pieces.every((piece) => /[.!?]$/.test(piece))).toBe(true)
  })

  it('breaks one very long sentence at commas or spaces', () => {
    const text = `${Array.from({ length: 80 }, (_, i) => `word${i}`).join(' ')}, and then ${Array.from({ length: 40 }, (_, i) => `more${i}`).join(' ')}.`
    const pieces = browserSpeechPieces(text, 100)
    for (const piece of pieces) expect(piece.length).toBeLessThanOrEqual(100)
    expect(pieces.join(' ')).toBe(text)
  })

  it('queues the pieces back to back and finishes after the last one', async () => {
    const spoken: Array<{ text: string; onend?: () => void }> = []
    class U { onend?: () => void; onerror?: () => void; lang = ''; rate = 1; constructor(public text: string) {} }
    vi.stubGlobal('SpeechSynthesisUtterance', U)
    Object.defineProperty(window, 'speechSynthesis', { value: { speak: (u: U) => spoken.push(u) }, configurable: true })
    let done = false
    const text = Array.from({ length: 30 }, (_, i) => `This is sentence number ${i + 1} of a long answer.`).join(' ')
    void speakWithBrowser(text, 'en-US').then(() => { done = true })
    expect(spoken.length).toBeGreaterThan(3)
    expect(spoken.map((u) => u.text).join(' ')).toBe(text)
    spoken[0]!.onend?.()
    await Promise.resolve()
    expect(done).toBe(false)
    spoken[spoken.length - 1]!.onend?.()
    await Promise.resolve()
    expect(done).toBe(true)
    vi.unstubAllGlobals()
  })

  it('skips a piece that fails but keeps reading, and stops when cancelled', async () => {
    const spoken: Array<{ text: string; onend?: () => void; onerror?: (e: { error: string }) => void }> = []
    class U { onend?: () => void; onerror?: (e: { error: string }) => void; lang = ''; rate = 1; constructor(public text: string) {} }
    vi.stubGlobal('SpeechSynthesisUtterance', U)
    Object.defineProperty(window, 'speechSynthesis', { value: { speak: (u: U) => spoken.push(u) }, configurable: true })
    const text = Array.from({ length: 30 }, (_, i) => `This is sentence number ${i + 1} of a long answer.`).join(' ')
    let done = false
    void speakWithBrowser(text, 'en-US').then(() => { done = true })
    spoken[0]!.onerror?.({ error: 'synthesis-failed' })
    await Promise.resolve()
    expect(done).toBe(false)
    spoken[1]!.onerror?.({ error: 'interrupted' })
    await Promise.resolve()
    expect(done).toBe(true)
    vi.unstubAllGlobals()
  })
})

describe('voice preferences', () => {
  it('default to a medium pause and tap to talk, and are saved', () => {
    const store = new Map<string, string>()
    const storage = { getItem: (key: string) => store.get(key) ?? null, setItem: (key: string, value: string) => void store.set(key, value) }
    expect(loadVoicePrefs(storage)).toEqual({ pause: 'medium', holdToTalk: false })
    saveVoicePrefs({ pause: 'long', holdToTalk: true }, storage)
    expect(loadVoicePrefs(storage)).toEqual({ pause: 'long', holdToTalk: true })
    store.set('ada.voice.pause', 'forever')
    expect(loadVoicePrefs(storage).pause).toBe('medium')
  })
})
