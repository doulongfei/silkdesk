import test from 'node:test';
import assert from 'node:assert/strict';
import { nearest, placement } from '../web/toolbar.js';

test('docking follows nearest physical edge and preserves a fractional offset on resize', () => {
  for (const [x, y, edge, pos] of [[0, 180, 'left', .25], [1200, 360, 'right', .5],
                                   [900, 0, 'top', .75], [300, 719, 'bottom', .25]]) {
    const saved = nearest(x, y, 1200, 720);
    assert.deepEqual(saved, {edge, pos});
    assert.deepEqual(nearest(x * 2, y * 2, 2400, 1440), saved);
  }
});

test('capture beyond the viewport and corrupt saved positions keep the handle reachable', () => {
  assert.deepEqual(nearest(-100, -2, 100, 50), {edge: 'left', pos: 0});
  assert.deepEqual(placement('right', 2), {edge: 'right', pos: 1});
  for (const [edge, pos] of [['right', null], ['bottom', Infinity], ['left', '1'], ['unknown', .2]])
    assert.deepEqual(placement(edge, pos), {edge: 'top', pos: .5});
});
