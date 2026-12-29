import { EventEmitter } from 'node:events';
import { describe, expect, it, vi } from 'vitest';
import { AiController } from './ai.controller.js';

const suggest = vi.fn(async (_photos: Buffer[]) => 'answer');
const controller = new AiController({ enabled: true, suggest } as never);
const send = async (body: unknown) => {
  suggest.mockClear();
  try {
    await controller.suggest({ body, user: { deviceId: 'd1' } } as never, new EventEmitter() as never);
  } catch (err) {
    const e = err as { getStatus(): number; getResponse(): { code: string } };
    expect(suggest).not.toHaveBeenCalled();
    return `${e.getStatus()} ${e.getResponse().code}`;
  }
  return suggest.mock.calls[0][0].map((b) => b.toString());
};
const b64 = (text: string) => Buffer.from(text).toString('base64');

describe('POST /ai/product-suggestions body', () => {
  it('takes one raw photo, or 1 to 4 in base64', async () => {
    expect(await send(Buffer.from('raw'))).toEqual(['raw']);
    expect(await send({ photos: [b64('a')] })).toEqual(['a']);
    expect(await send({ photos: ['a', 'bb', 'ccc', 'dddd'].map(b64) })).toEqual(['a', 'bb', 'ccc', 'dddd']);
  });

  it.each([
    ['no body', undefined],
    ['an empty raw body', Buffer.alloc(0)],
    ['null', null],
    ['another object', { photo: b64('a') }],
    ['photos that is no list', { photos: b64('a') }],
    ['no photo', { photos: [] }],
    ['five photos', { photos: Array(5).fill(b64('a')) }],
    ['a photo that is no text', { photos: [b64('a'), 7] }],
    ['an empty photo', { photos: [''] }],
    ['a data: URL', { photos: [`data:image/jpeg;base64,${b64('abc')}`] }],
    ['a stray character', { photos: ['YW*j'] }],
    ['a cut-off photo', { photos: ['YWJjZ'] }],
    ['padding in the middle', { photos: ['YQ==YQ=='] }],
  ])('refuses %s', async (_, body) => {
    expect(await send(body)).toBe('400 PRODUCT_IMAGE_INVALID');
  });
});
