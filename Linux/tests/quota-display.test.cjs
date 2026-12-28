'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const Q = require('../agentbar/static/quota-display.js');
const at = value => Date.parse(value) / 1000;
const near = (actual, expected) => assert.ok(Math.abs(actual - expected) < .000001, `${actual} != ${expected}`);
function inZone(zone, fn) {
  const previous = process.env.TZ;
  process.env.TZ = zone;
  try { fn(); } finally { if (previous == null) delete process.env.TZ; else process.env.TZ = previous; }
}

test('Codex shows one workspace and plan badge, other providers retain both labels', () => {
  const plan = 'self_serve_business_prolite';
  assert.deepEqual(Q.accountBadges('codex', plan, 'Acme · Business'), ['Acme · Business']);
  assert.deepEqual(Q.accountBadges('codex', plan, 'Business'), ['Business']);
  assert.deepEqual(Q.accountBadges('codex', 'prolite', 'Personal Pro'), ['Personal Pro']);
  assert.deepEqual(Q.accountBadges('codex', 'team', 'Acme · Team'), ['Acme · Team']);
  assert.deepEqual(Q.accountBadges('codex', null, null), []);
  assert.deepEqual(Q.accountBadges('githubCopilot', 'Pro', 'Acme'), ['Pro', 'Acme']);
});

test('history days follow local midnight and identify weekdays and weekends across ranges', () => inZone('Asia/Shanghai', () => {
  const start = at('2026-11-04T23:30:00+08:00'), end = at('2026-11-05T12:00:00+08:00');
  const days = Q.calendarDays(start, end);
  assert.deepEqual(days.map(day => [day.date, day.label, day.weekday]), [
    ['2026-11-04', '11/4', '周三'], ['2026-11-05', '11/5', '周四']
  ]);
  assert.equal(days[1].start, at('2026-11-05T00:00:00+08:00'));
  assert.ok(days.every(day => !day.isWeekend));
  const wider = Q.calendarDays(start - 7 * 86400, end);
  assert.deepEqual(wider.filter(day => day.isWeekend).map(day => day.date), ['2026-10-31', '2026-11-01']);
  assert.equal(wider.find(day => day.date === days[1].date).isWeekend, days[1].isWeekend);
  assert.equal(Q.calendarDays(start, days[1].start).length, 1);
  assert.deepEqual(Q.calendarDays(end, start), []);
}));

test('history days cross month and year boundaries without merging dates', () => inZone('UTC', () => {
  const days = Q.calendarDays(at('2026-12-31T12:00:00Z'), at('2027-01-02T00:00:00Z'));
  assert.deepEqual(days.map(day => day.date), ['2026-12-31', '2027-01-01']);
  assert.equal(days[0].end, days[1].start);
  assert.ok(days.every(day => !day.isWeekend));
}));

test('history days preserve 23-hour and 25-hour daylight-saving days', () => inZone('America/New_York', () => {
  for (const [start, end, expected] of [
    ['2026-03-07T00:00:00-05:00', '2026-03-10T00:00:00-04:00', [24, 23, 24]],
    ['2026-10-31T00:00:00-04:00', '2026-11-03T00:00:00-05:00', [24, 25, 24]]
  ]) {
    const days = Q.calendarDays(at(start), at(end));
    assert.deepEqual(days.map(day => (day.end - day.start) / 3600), expected);
    assert.ok(days.every(day => new Date(day.start * 1000).getHours() === 0));
    assert.ok(days.slice(1).every((day, index) => day.start === days[index].end));
  }
}));

test('desktop fallback percentage boundaries', () => {
  for (const [value, state] of [[100, 'healthy'], [75, 'healthy'], [74.99, 'warning'], [45, 'warning'], [44.99, 'low'], [20, 'low'], [19.99, 'empty'], [0, 'empty']]) {
    assert.equal(Q.stateFor(value), state);
  }
});

test('five pacing states use fixed working-hour offsets with desktop boundary equality', () => inZone('UTC', () => {
  const now = at('2026-09-04T00:00:00Z'), reset = now + 3 * 86400;
  near(Q.baselineRemainingPercent(reset, 7 * 86400, now), 20);
  for (const [remaining, state] of [[27.6, 'surplus'], [27.5, 'comfortable'], [22.6, 'comfortable'],
    [22.5, 'healthy'], [17.5, 'healthy'], [17.4, 'warning'], [12.5, 'warning'], [12.4, 'empty']]) {
    assert.equal(Q.stateFor(remaining, reset, 7 * 86400, now), state);
  }
  const midday = at('2026-09-02T12:00:00Z');
  const shortReset = midday + 2.5 * 3600;
  near(Q.baselineRemainingPercent(shortReset, 5 * 3600, midday), 50);
  for (const [remaining, state] of [[70.1, 'comfortable'], [70, 'healthy'], [30, 'healthy'], [29, 'warning'], [0, 'empty']]) {
    assert.equal(Q.stateFor(remaining, shortReset, 5 * 3600, midday), state);
  }
}));

test('fresh windows, monthly normalization, weekends and partial weekdays match desktop', () => inZone('UTC', () => {
  const end = at('2026-09-07T00:00:00Z');
  near(Q.baselineRemainingPercent(end, 7 * 86400, end - 7 * 86400), 100);
  near(Q.baselineRemainingPercent(end, 7 * 86400, end - 8 * 86400), 100);
  near(Q.baselineRemainingPercent(end, 30 * 86400, at('2026-09-04T00:00:00Z')), 5);
  for (const now of ['2026-09-05T00:00:00Z', '2026-09-06T12:00:00Z', '2026-09-07T00:00:00Z']) near(Q.baselineRemainingPercent(at('2026-09-08T00:00:00Z'), 7 * 86400, at(now)), 20);
  near(Q.baselineRemainingPercent(at('2026-09-05T17:00:00Z'), 5 * 3600, at('2026-09-05T12:00:00Z')), 0);
  for (const [now, reset, expected] of [
    ['2026-09-04T22:00:00Z', '2026-09-05T02:00:00Z', 2 / 3 * 100],
    ['2026-09-06T22:00:00Z', '2026-09-07T02:00:00Z', 100],
    ['2026-09-07T01:00:00Z', '2026-09-07T02:00:00Z', 50]
  ]) near(Q.baselineRemainingPercent(at(reset), 5 * 3600, at(now),
    Q.normalizeWorkingHours(Array.from({length: 24}, (_, hour) => hour))), expected);
}));

test('browser local timezone and daylight-saving boundaries match native tests', () => {
  const now = at('2026-09-04T15:00:00Z'), reset = at('2026-09-04T20:00:00Z');
  inZone('Asia/Shanghai', () => {
    near(Q.baselineRemainingPercent(reset, 10 * 3600, now), 0);
    assert.equal(Q.stateFor(10, reset, 10 * 3600, now), 'healthy');
  });
  inZone('UTC', () => assert.equal(Q.stateFor(10, reset, 10 * 3600, now), 'warning'));
  for (const [zone, current, end, expected] of [
    ['America/New_York', '2026-03-06T00:00:00-05:00', '2026-03-09T00:00:00-04:00', 20],
    ['America/New_York', '2026-10-30T00:00:00-04:00', '2026-11-02T00:00:00-05:00', 20],
    ['America/Santiago', '2026-09-04T00:00:00-04:00', '2026-09-07T00:00:00-03:00', 20]
  ]) inZone(zone, () => near(Q.baselineRemainingPercent(at(end), 7 * 86400, at(current)), expected));
});

test('weekly schedule migrates old hours and evaluates each local day independently', () => inZone('UTC', () => {
  const old = Q.normalizeWorkingHours([16, 9, 9, -1, 24]);
  assert.deepEqual(old, [[9, 16], [9, 16], [9, 16], [9, 16], [9, 16], [], []]);
  assert.deepEqual(Q.normalizeWorkingHours([]), [[], [], [], [], [], [], []]);
  assert.equal(Q.normalizeWorkingHours(null), Q.defaultWorkingHours);
  const weekly = Q.normalizeWorkingHours([[9, 10], [], [], [], [], [14, 15, 16, 17], []]);
  const reset = at('2026-11-30T09:00:00Z');
  for (const now of ['2026-11-24T12:00:00Z', '2026-11-28T14:00:00Z']) {
    near(Q.baselineRemainingPercent(reset, 7 * 86400, at(now), weekly), 4 / 6 * 100);
    assert.equal(Q.stateFor(16, reset, 7 * 86400, at(now), weekly), 'empty');
  }
  near(Q.baselineRemainingPercent(reset, 7 * 86400, at('2026-11-28T16:00:00Z'), weekly), 2 / 6 * 100);
}));

test('history budget uses the same working hours as the gauge and clips at pacing boundaries', () => inZone('UTC', () => {
  const hour = value => at(`2026-09-02T${String(value).padStart(2, '0')}:00:00Z`);
  const work = Q.normalizeWorkingHours([16, 9, 10, 11, 13, 14, 15, 16, -1, 24]);
  const sample = {sampled_at: hour(10), resets_at: hour(15), used: 3000};
  const current = Q.projectHistory([sample], 5 * 3600, true, hour(11), work);
  const points = current.periods[0];
  assert.deepEqual(points.map(point => point.time), [10, 11, 12, 13, 14, 15].map(hour));
  assert.deepEqual(points.map(point => point.remaining), [100, 75, 50, 50, 25, 0]);
  assert.deepEqual(points.map(point => point.critical), [25, 0, 0, 0, 0, 0]);
  assert.deepEqual(points.map(point => point.surplus), [100, 100, 100, 100, 100, 75]);
  assert.equal(Q.baselineRemainingPercent(hour(15), 5 * 3600, hour(12), work), 50);
  const off = Q.normalizeWorkingHours([]);
  assert.equal(Q.baselineRemainingPercent(hour(15), 5 * 3600, hour(12), off), 0);
  assert.equal(Q.stateFor(0, hour(15), 5 * 3600, hour(12), off), 'empty');
  assert.equal(Q.stateFor(1, hour(15), 5 * 3600, hour(12), off), 'healthy');
  assert.deepEqual(Q.projectHistory([sample], 5 * 3600, true, hour(11), off).periods, []);
  assert.deepEqual(current.segments, [[sample]]);
  assert.equal(current.nextReset, hour(15));
  assert.equal(current.observedEnd, hour(10));
  for (const [isCurrent, now] of [[false, hour(11)], [true, hour(15)]]) {
    assert.equal(Q.projectHistory([sample], 5 * 3600, isCurrent, now, work).nextReset, null);
  }
}));

test('finite history uses one reference time and caps only the future at the reset', () => inZone('UTC', () => {
  const now = at('2026-11-23T12:00:00Z');
  const start = now - 3600;
  const row = {sampled_at: now - 60, used: 3000};
  for (const [reset, current, cap] of [[now + 1800, true, now + 1800], [now + 7200, true, now + 3600],
    [now + 1800, false, now + 3600], [now - 10, true, now + 3600], [null, true, now + 3600]]) {
    const result = Q.projectHistory([{...row, resets_at: reset}], 18000, current, now, Q.defaultWorkingHours, start);
    assert.equal(result.start, start);
    assert.equal(result.end, cap);
    assert.equal(result.observedEnd, row.sampled_at);
    assert.ok(result.periods.flat().every(point => point.time >= start && point.time <= cap));
  }
  const projected = Q.projectHistory([{...row, resets_at: now + 7200}], 18000, true, now);
  assert.equal(projected.start, row.sampled_at);
  assert.equal(projected.end, now + 7200);
}));

test('selected weekend offsets follow the repeated local hour during DST', () => inZone('America/New_York', () => {
  const hours = Array.from({length: 7}, () => Array.from({length: 24}, (_, hour) => hour));
  const now = at('2026-11-01T01:30:00-04:00');
  const reset = at('2026-11-01T04:00:00-05:00');
  const result = Q.projectHistory([{sampled_at: now, used: 3000, resets_at: reset}], 21600, true, now, hours);
  near(result.periods[0][0].warning, Q.baselineRemainingPercent(reset, 21600, at('2026-11-01T01:30:00-05:00'), hours));
  assert.equal(result.periods[0][0].surplus, 100);
}));

test('history budget and usage segments restart at resets and leave unlimited periods blank', () => inZone('UTC', () => {
  const hour = value => at(`2026-09-02T${String(value).padStart(2, '0')}:00:00Z`);
  const rows = [
    {sampled_at: hour(9), resets_at: hour(12), used: 2000},
    {sampled_at: hour(10), used: 0, unlimited: true},
    {sampled_at: hour(11), resets_at: hour(12), used: 6000},
    {sampled_at: hour(12), resets_at: hour(15), used: 0, event: 'reset'},
  ];
  const result = Q.projectHistory(rows, 3 * 3600, true, hour(13));
  assert.deepEqual(result.segments, [[rows[0]], [rows[2]], [rows[3]]]);
  assert.deepEqual(result.periods.map(period => [period[0].time, period.at(-1).time]), [
    [hour(9), hour(10)], [hour(11), hour(12)], [hour(12), hour(15)],
  ]);
}));

test('unknown or expired schedules fall back and unlimited remains healthy', () => {
  const now = 1700000000;
  for (const [reset, duration] of [[null, 18000], [now - 1, 18000], [now + 60, null]]) assert.equal(Q.stateFor(60, reset, duration, now), 'warning');
  for (const duration of [0, -1, Infinity, NaN]) assert.equal(Q.baselineRemainingPercent(now + 1, duration, now), null);
  assert.equal(Q.metricState({id: 'unknown', title: 'Unknown', usedPercent: 100, isUnlimited: true}), 'healthy');
});

test('window identifiers and titles use desktop duration rules', () => {
  for (const [id, title, hours] of [['window-300', '5 hour window', 5], ['gpt-5-3-codex-spark-window-10080', 'GPT-5.3-Codex-Spark 7 day window', 168], ['claude-five_hour', 'Session (5h)', 5], ['claude-seven_day_opus', 'Opus weekly', 168], ['zai-token-limit', 'Token usage 5 hour window', 5], ['copilot', 'Premium requests / month', 720]]) assert.equal(Q.windowDuration(id, title), hours * 3600);
  assert.equal(Q.windowDuration('gemini-2.5-pro', 'Gemini 2.5 Pro'), null);
});

test('reset labels include a relative duration and the local reset clock time', () => inZone('Asia/Shanghai', () => {
  const now = at('2026-10-27T04:00:00Z');
  assert.equal(Q.resetLabel(now + 86400 + 3660, now), 'Resets 1 day, 1 hr at 13:01');
  assert.equal(Q.resetLabel(now + 125, now), 'Resets 2 min, 5 sec at 12:02');
  assert.match(Q.resetLabel(now - 60, now), /1 min ago at 11:59$/);
  assert.equal(Q.resetLabel(null, now), '');
}));

test('credit status filtering and expiry ordering match desktop', () => {
  assert.deepEqual(Q.availableCredits({credits: [
    {idSuffix: 'used', status: 'redeemed', expiresAt: 1}, {idSuffix: 'late', status: 'available', expiresAt: 20},
    {idSuffix: 'none', status: ' AVAILABLE ', expiresAt: null}, {idSuffix: 'first', status: 'available', expiresAt: 10}
  ]}).map(credit => credit.idSuffix), ['first', 'late', 'none']);
  assert.equal(Q.compactRemainingLabel('  $120.50 / $200 left  '), '$120.50/$200 left');
  assert.equal(Q.compactRemainingLabel('50 monthly credits left'), '50 left');
});

test('provider totals require all matching windows and exclude GPT reserve', () => {
  const metric = {id: 'window-10080', title: '7 day window', usedPercent: 20, resetsAt: 2000};
  const reserve = {...metric, id: 'reserve', participatesInOverallQuotaStatus: false};
  const first = {metrics: [metric, reserve]}, second = {metrics: [{...metric, usedPercent: 80, resetsAt: 1000}]};
  const totals = Q.completeAggregates([first, second]);
  assert.equal(totals.length, 1);assert.equal(totals[0].remainingPercent, 50);assert.equal(totals[0].resetsAt, 1000);
  assert.deepEqual(Q.completeAggregates([first, null]), []);
  assert.deepEqual(Q.completeAggregates([first, {metrics: []}]), []);
});

test('holidays reduce both the weekly budget and remaining hours across the year boundary', () => inZone('Asia/Shanghai', () => {
  const days = {'2027-01-01': true};
  const now = at('2026-12-30T17:00:00+08:00');
  const reset = at('2027-01-04T00:00:00+08:00');
  const weekly = 7 * 86400;
  near(Q.baselineRemainingPercent(reset, weekly, now), 40);
  near(Q.baselineRemainingPercent(reset, weekly, now, Q.defaultWorkingHours, days), 25);
  const rows = [{sampled_at: now, used: 7500, resets_at: reset}];
  const projected = Q.projectHistory(rows, weekly, true, now, Q.defaultWorkingHours, null, days);
  near(projected.periods[0][0].remaining, 25);
  assert.equal(projected.nextReset, reset);
  assert.deepEqual(projected.segments, [rows]);
  assert.equal(Q.metricState({id: 'seven_day', usedPercent: 75, resetsAt: reset}, now, Q.defaultWorkingHours, days), 'healthy');
  assert.equal(Q.stateFor(25, reset, weekly, now), 'empty');
  assert.equal(Q.calendarDays(now, reset, days).find(d => d.date === '2027-01-01').isOffDay, true);
}));

test('a holiday freezes all budget thresholds but does not drop actual usage or hide exhaustion', () => inZone('America/New_York', () => {
  const days = {'2026-11-01': true};
  const hours = Array.from({length: 7}, () => Array.from({length: 24}, (_, i) => i));
  const start = at('2026-11-01T00:00:00-04:00'), end = at('2026-11-02T00:00:00-05:00');
  const reset = end + 4 * 3600;
  const rows = [{sampled_at: start - 3600, used: 1000, resets_at: reset}, {sampled_at: end, used: 2000, resets_at: reset}];
  const period = Q.projectHistory(rows, 33 * 3600, true, end, hours, null, days).periods[0];
  const a = period.find(p => p.time === start), b = period.find(p => p.time === end);
  near(a.remaining, 50);
  assert.deepEqual({...a, time: end}, b);
  const within = [{sampled_at: start, used: 9800, resets_at: start + 5 * 3600}];
  const result = Q.projectHistory(within, 5 * 3600, true, start, hours, null, days);
  assert.deepEqual(result.periods, []);
  assert.deepEqual(result.segments, [within]);
  assert.equal(Q.stateFor(2, within[0].resets_at, 5 * 3600, start, hours, days), 'healthy');
  assert.equal(Q.stateFor(0, within[0].resets_at, 5 * 3600, start, hours, days), 'empty');
}));

test('make-up workdays use the first configured weekday and respect partial hours and breaks', () => inZone('Asia/Shanghai', () => {
  const days = {'2027-02-14': false};
  const hours = [[], [9, 10, 13], [9], [], [], [], []];
  const reset = at('2027-02-14T14:00:00+08:00'), now = at('2027-02-14T12:00:00+08:00');
  near(Q.baselineRemainingPercent(reset, 4.5 * 3600, now, hours), 0);
  near(Q.baselineRemainingPercent(reset, 4.5 * 3600, now, hours, days), 40);
  const [day] = Q.calendarDays(now, reset, days);
  assert.equal(day.isWeekend, true);
  assert.equal(day.isOffDay, false);
  near(Q.baselineRemainingPercent(reset, 5 * 3600, now, Q.normalizeWorkingHours([]), days), 0);
}));
