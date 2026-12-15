import { describe, test } from 'node:test'
import assert from 'node:assert'

import { makeRunner } from '../src'
import { structprovider } from '../compat/struct'


// An SDK with members beyond the ones the provider sets: a method, a field,
// and a tester that builds another instance.
class SDK {
  _mode: string
  _features: any = { base: true }

  constructor(mode: string) {
    this._mode = mode
  }

  options() {
    return { mode: this._mode }
  }

  utility() {
    const sdk = this
    return {
      mode: (ctx: any) => ctx.client._mode + ':' + ctx.client.options().mode + ':' + (ctx.client === sdk),
    }
  }

  tester(options: any) {
    return new SDK(options.mode)
  }
}


describe('struct compat provider', () => {

  test('every SDK member reads through the provider', () => {
    const sdk = new SDK('root')
    const provider: any = structprovider(sdk)

    assert.equal(provider._mode, 'root')
    assert.deepEqual(provider.options(), { mode: 'root' })
    assert.deepEqual(provider._features, { base: true })
    assert.equal(provider.sdk, sdk)
    assert.equal('function', typeof provider.subject('mode'))
    assert.equal('function', typeof provider.utility().mode)
    assert.equal(provider.tester({ mode: 't' })._mode, 't')
  })


  test('a DEF.client provider delegates to its own SDK', async () => {
    const provider: any = structprovider(new SDK('root'))
    const client: any = await provider.client({ mode: 'other' })

    assert.equal(client._mode, 'other')
    assert.deepEqual(client.options(), { mode: 'other' })
    assert.equal(client.sdk._mode, 'other')
    assert.equal('function', typeof client.client)
  })


  test('a DEF.client entry reaches SDK members through ctx.client', async () => {
    const spec = {
      DEF: { client: { other: { test: { options: { mode: 'other' } } } } },
      g: {
        set: [
          { ctx: {}, out: 'root:root:false' },
          { client: 'other', ctx: {}, out: 'other:other:false' },
        ],
      },
    }
    const run = await (await makeRunner(spec, structprovider(new SDK('root'))))('mode')
    await run.runset(run.spec.g)
  })


  test('an assignment lands on the provider, and through sdk on the instance', () => {
    const sdk = new SDK('root')
    const provider: any = structprovider(sdk)

    provider._features = { wrapper: true }
    assert.deepEqual(sdk._features, { base: true })
    assert.deepEqual(provider._features, { wrapper: true })

    provider.sdk._features = { instance: true }
    assert.deepEqual(sdk._features, { instance: true })
  })
})
