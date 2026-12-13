import { describe, expect, test } from 'claude-code/testing'

import { clean, displayWidth, fitsOnOneRow, parseSuggestions } from '../hooks/register'

const ANSWER = 'I wrote tests for the login form and they all pass locally, so the branch is ready.'
const REPLY = JSON.stringify([
  { label: 'Run the tests', prompt: 'Run the login tests again' },
  { label: 'Same for signup', prompt: 'Add the same check to signup.ts' },
  { label: 'Open a PR', prompt: 'Open a draft PR' },
])

const wait = () => new Promise(done => (globalThis as any).setTimeout(done, 20))

type Engine = { forks: string[]; fills: string[] }

// Stands for the engine beneath the mod.
function engine(on: any, opts: { reply?: string; agents?: unknown[]; hang?: boolean; off?: string } = {}): Engine {
  const seen: Engine = { forks: [], fills: [] }
  on('env.get', (_$: any, e: any) => ({ value: e.name === 'NEXT_STEPS_OFF' ? opts.off : undefined }))
  on('session.start', (_$: any, e: any) => ({ sessionId: 's', cwd: e.cwd }))
  on('turn.start', (_$: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  on('agent.list', () => ({ value: opts.agents ?? [] }))
  on('command.list', () => ({ value: [{ name: 'commit', description: 'Commit the work', source: 'plugin' }] }))
  on('model.fork', async (_$: any, e: any) => {
    seen.forks.push(e.prompt)
    if (opts.hang) await new Promise(() => {})
    return { value: { isAnswered: true, text: opts.reply ?? REPLY, usage: { input_tokens: 1, output_tokens: 1 } } }
  })
  on('clock.sleep', async () => {
    if (!opts.hang) await new Promise(() => {})
    return { value: undefined }
  })
  on('prompt.suggest', () => ({ isShown: true }))
  on('prompt.fill', (_$: any, e: any) => {
    seen.fills.push(e.text)
    return { isFilled: true }
  })
  on('ui.toast', () => ({ value: undefined }))
  on('ui.render', ($: any, e: any) => {
    const { Text } = $.ui.resolve(e)
    return Text({ children: 'band below' })
  })
  return seen
}

async function finishTurn($: any, extra: Record<string, unknown> = {}, isInteractive = true) {
  await $.session.start({ surface: isInteractive ? 'terminal' : null, isInteractive, cwd: '/work' })
  await $.turn.start({ text: 'add tests', turnId: 't1' })
  await $.turn.complete({ reason: 'answer', answer: ANSWER, durationMs: 1, isAborted: false, turnId: 't1', ...extra })
  await wait()
}

const band = ($: any, bodyColumns = 200, maxRows = 20) =>
  $.ui.mount({
    plugin: 'next-steps',
    surface: 'terminal',
    component: 'AbovePrompt',
    props: { hasSurvey: false, isWorking: false, isCollapsed: false, maxRows, bodyColumns },
  })

const rowBoxes = (node: any): number =>
  node === null || typeof node !== 'object'
    ? 0
    : (node.type === 'Box' && node.props?.flexDirection === 'row' ? 1 : 0) +
      (node.children ?? []).reduce((n: number, c: any) => n + rowBoxes(c), 0)

describe('next-steps', () => {
  test('offers the suggestions after a turn and a press fills the prompt', async ($, on) => {
    const seen = engine(on)
    await finishTurn($)
    const ui = await band($)
    expect(await ui.findAll({ type: 'Button' })).toHaveLength(4)
    expect(await ui.find({ type: 'Text', text: /band below/ })).toBeDefined()
    await ui.press({ key: 'pick-2' })
    await wait()
    expect(seen.fills).toEqual(['Add the same check to signup.ts'])
    await ui.unmount()
  })

  test('a session with nobody at the prompt asks nothing', async ($, on) => {
    const seen = engine(on)
    await finishTurn($, {}, false)
    expect(seen.forks).toHaveLength(0)
  })

  test('NEXT_STEPS_OFF turns it off', async ($, on) => {
    const seen = engine(on, { off: '1' })
    await finishTurn($)
    expect(seen.forks).toHaveLength(0)
  })

  test('NEXT_STEPS_OFF=0 leaves it on', async ($, on) => {
    const seen = engine(on, { off: '0' })
    await finishTurn($)
    expect(seen.forks).toHaveLength(1)
  })

  test('a subagent turn asks nothing', async ($, on) => {
    const seen = engine(on)
    await finishTurn($, { agentId: 'a1' })
    expect(seen.forks).toHaveLength(0)
  })

  test('nothing is asked while a background agent runs', async ($, on) => {
    const seen = engine(on, { agents: [{ id: 'a1', status: 'running' }] })
    await finishTurn($)
    expect(seen.forks).toHaveLength(0)
    const ui = await band($)
    expect(await ui.findAll({ type: 'Button' })).toHaveLength(0)
    await ui.unmount()
  })

  test('a fork that never answers stops showing next steps', async ($, on) => {
    engine(on, { hang: true })
    await finishTurn($)
    const ui = await band($)
    expect(await ui.find({ type: 'Text', text: /next steps/ })).toBeUndefined()
    await ui.unmount()
  })

  test('one row when it fits, one per row when narrow', async ($, on) => {
    engine(on)
    await finishTurn($)
    const wide = await band($, 200)
    expect(rowBoxes(await wide.drawn())).toBe(1)
    await wide.unmount()
    const narrow = await band($, 40)
    expect(rowBoxes(await narrow.drawn())).toBe(0)
    await narrow.unmount()
  })

  test('layout rows keeps one per row in a wide band', { options: { layout: 'rows' } }, async ($, on) => {
    engine(on)
    await finishTurn($)
    const ui = await band($, 200)
    expect(rowBoxes(await ui.drawn())).toBe(0)
    await ui.unmount()
  })

  test('the language option reaches the fork', { options: { language: 'French' } }, async ($, on) => {
    const seen = engine(on)
    await finishTurn($)
    expect(seen.forks[0]).toContain('in French')
  })
})

describe('parseSuggestions', () => {
  test('drops an over-long prompt instead of cutting it', () => {
    const long = 'x'.repeat(601)
    const items = parseSuggestions(JSON.stringify([{ label: 'a', prompt: long }, { label: 'b', prompt: 'ok' }]), null)
    expect(items.map(i => i.prompt)).toEqual(['ok'])
  })

  test('drops a duplicate whatever its case', () => {
    const items = parseSuggestions(JSON.stringify([{ prompt: 'Open a PR' }, { prompt: 'open a pr' }]), null)
    expect(items).toHaveLength(1)
  })

  test('refuses tag characters and strips escapes', () => {
    const tagged = 'run' + String.fromCodePoint(0xe0041)
    const esc = String.fromCharCode(27)
    const items = parseSuggestions(JSON.stringify([{ prompt: tagged }, { prompt: esc + '[31mred' + esc + '[0m' }]), null)
    expect(items.map(i => i.prompt)).toEqual(['red'])
  })

  test('drops a slash prompt naming an unknown command', () => {
    const items = parseSuggestions(JSON.stringify([{ prompt: '/nope x' }, { prompt: '/commit now' }]), new Set(['commit']))
    expect(items.map(i => i.prompt)).toEqual(['/commit now'])
  })
})

describe('width', () => {
  test('wide characters count two', () => {
    expect(displayWidth('ab')).toBe(2)
    expect(displayWidth(String.fromCodePoint(0x65e5, 0x672c))).toBe(4)
  })

  test('fitsOnOneRow measures labels, hotkeys and dismiss', () => {
    // next: 6 + (1: a) 4 + gap 2 + 0: dismiss 10 = 22
    expect(fitsOnOneRow(['a'], 22)).toBe(true)
    expect(fitsOnOneRow(['a'], 21)).toBe(false)
    expect(fitsOnOneRow(['a'.repeat(30)], 20)).toBe(false)
  })

  test('clean caps a label with an ellipsis', () => {
    expect(clean('abcdef', 4)).toBe('abc' + String.fromCodePoint(0x2026))
  })
})
