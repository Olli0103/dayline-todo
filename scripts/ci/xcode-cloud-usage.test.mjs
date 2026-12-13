// Tests of the Xcode Cloud budget's pure parts (issue #237): node --test scripts/ci/
import assert from 'node:assert/strict';
import test from 'node:test';
import {
  TransientError, decide, isFinished, laneAfterError, periodStart, runHours, withRetry,
} from './xcode-cloud-usage.mjs';

test('the period starts on the first day of the UTC month unless given', () => {
  const now = new Date('2026-12-09T13:45:00Z');
  assert.equal(periodStart(now).toISOString(), '2026-12-01T00:00:00.000Z');
  assert.equal(periodStart(now, '2026-12-05T10:00:00Z').toISOString(), '2026-12-05T10:00:00.000Z');
  assert.throws(() => periodStart(now, 'yesterday'));
});

test('a run counts the durations of its actions; an unfinished one until now', () => {
  const now = new Date('2026-12-09T12:00:00Z');
  const actions = [
    { startedDate: '2026-12-09T10:00:00Z', finishedDate: '2026-12-09T10:15:00Z' },
    { startedDate: '2026-12-09T11:30:00Z' },
    { startedDate: null, finishedDate: null },
  ];
  assert.equal(runHours(actions, now), 0.75);
  assert.equal(isFinished(actions), false);
  assert.equal(isFinished([actions[0], actions[2]]), true);
});

test('the lane is on below the limit and off at it', () => {
  assert.equal(decide(219.9, 220), 'on');
  assert.equal(decide(220, 220), 'off');
  assert.equal(decide(300, 220), 'off');
});

// Issue #338: one 500 from App Store Connect sent a pull request's iPhone tests to the Mac.
test('a transient error is retried once after a pause; other errors are not', async () => {
  const quiet = { delayMs: 5, sleep: async () => {}, log: () => {} };
  let calls = 0;
  assert.equal(await withRetry(async () => {
    calls++;
    if (calls === 1) throw new TransientError('App Store Connect answered 500');
    return 'counted';
  }, quiet), 'counted');
  assert.equal(calls, 2);

  calls = 0;
  await assert.rejects(withRetry(async () => { calls++; throw new TransientError('answered 503'); }, quiet), TransientError);
  assert.equal(calls, 2);

  calls = 0;
  await assert.rejects(withRetry(async () => { calls++; throw new Error('answered 401'); }, quiet), /401/);
  assert.equal(calls, 1);
});

test('the lane is unknown after a transient error and off after any other', () => {
  assert.equal(laneAfterError(new TransientError('answered 500')), 'unknown');
  assert.equal(laneAfterError(new Error('no App Store Connect key in the key folder')), 'off');
});
