// 对齐 AgentQuotaBaseline 与 AgentQuotaDisplayColor；日期按浏览器本地时区计算。
'use strict';

(() => {
  const ranks = {surplus: -2, comfortable: -1, healthy: 0, warning: 1, low: 2, empty: 3};
  const clamp = value => Math.max(0, Math.min(100, value));
  const weekdays = Object.freeze(['周一', '周二', '周三', '周四', '周五', '周六', '周日']);
  const defaultDay = Object.freeze([9, 10, 11, 12, 13, 14, 15, 16]);
  const offDay = Object.freeze([]);
  const defaultWorkingHours = Object.freeze([...Array(5).fill(defaultDay), offDay, offDay]);
  const timeOffsets = {surplus: -10800, comfortable: -3600, warning: 3600, critical: 10800};

  function normalizeWorkingHours(value) {
    const normalizeDay = hours => [...new Set(hours.filter(hour => Number.isInteger(hour) && hour >= 0 && hour < 24))].sort((a, b) => a - b);
    if (Array.isArray(value) && value.length === 7 && value.every(Array.isArray)) return value.map(normalizeDay);
    // 旧版 Web 每个工作日共用一张小时表，周末留空。
    if (Array.isArray(value) && !value.some(Array.isArray)) {
      return [...Array.from({length: 5}, () => normalizeDay(value)), [], []];
    }
    return defaultWorkingHours;
  }

  function calendarDays(start, end, holidays = {}) {
    if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start) return [];
    const days = [];
    let cursor = new Date(start * 1000);
    cursor.setHours(0, 0, 0, 0);
    while (cursor.getTime() / 1000 < end) {
      const year = cursor.getFullYear(), month = cursor.getMonth(), day = cursor.getDate();
      // 使用下一个本地日期，夏令时切换日可能是 23 或 25 小时。
      const next = new Date(year, month, day + 1);
      const weekdayIndex = (cursor.getDay() + 6) % 7;
      const date = `${year}-${String(month + 1).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
      days.push({start: cursor.getTime() / 1000, end: next.getTime() / 1000,
        date, holiday: holidays[date], isOffDay: holidays[date] ?? (weekdayIndex >= 5),
        label: `${month + 1}/${day}`, weekday: weekdays[weekdayIndex],
        weekdayIndex, isWeekend: weekdayIndex >= 5});
      cursor = next;
    }
    return days;
  }

  function windowDuration(id, title) {
    const trailing = /(?:^|-)window-(\d+)$/i.exec(id);
    if (trailing && Number(trailing[1]) > 0) return Number(trailing[1]) * 60;
    const normalized = id.toLowerCase().replace(/-/g, '_');
    if (normalized.includes('five_hour')) return 5 * 3600;
    if (normalized.includes('seven_day')) return 7 * 86400;
    const tokens = title.toLowerCase().split(/[^\p{L}\p{N}.]+/u).filter(Boolean);
    const units = {second: 1, minute: 60, hour: 3600, day: 86400, week: 7 * 86400, month: 30 * 86400};
    const short = {s: 1, m: 60, h: 3600, d: 86400, w: 7 * 86400};
    for (let index = 0; index < tokens.length; index++) {
      const value = Number(tokens[index]);
      const unit = tokens[index + 1]?.replace(/s$/, '');
      if (value > 0 && units[unit]) return value * units[unit];
      const compact = /^(\d+(?:\.\d+)?)([smhdw])$/.exec(tokens[index]);
      if (compact) return Number(compact[1]) * short[compact[2]];
    }
    const lower = title.toLowerCase();
    if (lower.includes('weekly')) return 7 * 86400;
    if (lower.includes('monthly') || lower.includes('/ month')) return 30 * 86400;
    return null;
  }

  function quotaBaseline(reset, duration, workingHours = defaultWorkingHours, holidays = {}) {
    if (!Number.isFinite(reset) || !Number.isFinite(duration) || duration <= 0) return null;
    const weeklyRanges = workingHours.map(hours => {
      const ranges = [];
      for (const hour of hours) {
        const previous = ranges[ranges.length - 1];
        if (previous?.[1] === hour) previous[1]++;
        else ranges.push([hour, hour + 1]);
      }
      return ranges;
    });
    const start = reset - duration;
    const intervals = [];
    if (weeklyRanges.some(ranges => ranges.length)) {
      const makeupRanges = weeklyRanges.slice(0, 5).find(ranges => ranges.length);
      for (const day of calendarDays(start, reset, holidays)) {
        // 假期从整个周期和剩余时间同时剔除，普通周末仍按用户排班。
        if (day.holiday === true) continue;
        const date = new Date(day.start * 1000);
        const atHour = hour => hour === 24 ? day.end :
          new Date(date.getFullYear(), date.getMonth(), date.getDate(), hour).getTime() / 1000;
        const ranges = day.holiday === false && makeupRanges ? makeupRanges : weeklyRanges[day.weekdayIndex];
        for (const [from, to] of ranges) {
          const lower = Math.max(start, atHour(from));
          const upper = Math.min(reset, atHour(to));
          if (upper > lower) intervals.push([lower, upper]);
        }
      }
    }
    const total = intervals.reduce((sum, [from, to]) => sum + (to - from), 0);
    const remainingTime = time => intervals.reduce((sum, [from, to]) => sum + Math.max(0, to - Math.max(time, from)), 0);
    const percent = seconds => total > 0 ? clamp(100 * seconds / total) : 0;
    function pointAt(time) {
      const seconds = remainingTime(time);
      return {time, remaining: percent(seconds),
        surplus: percent(seconds - timeOffsets.surplus),
        comfortable: percent(seconds - timeOffsets.comfortable),
        warning: percent(seconds - timeOffsets.warning),
        critical: percent(seconds - timeOffsets.critical)};
    }
    function points(from, to) {
      const times = new Set([from, to]);
      const add = time => { if (time >= from && time <= to) times.add(time); };
      let remaining = 0;
      for (let index = intervals.length - 1; index >= 0; index--) {
        const [start, end] = intervals[index];
        add(start);
        add(end);
        // 阈值抵达 0% 或 100% 后不再变化，给折线补上钳位位置。
        for (const offset of Object.values(timeOffsets)) {
          for (const limit of [offset, total + offset]) {
            const secondsFromEnd = limit - remaining;
            if (secondsFromEnd > 0 && secondsFromEnd < end - start) add(end - secondsFromEnd);
          }
        }
        remaining += end - start;
      }
      return [...times].sort((a, b) => a - b).map(pointAt);
    }
    return {hasWorkingTime: total > 0, remainingAt: time => percent(remainingTime(time)), pointAt, points};
  }

  function baselineRemainingPercent(reset, duration, now = Date.now() / 1000, workingHours = defaultWorkingHours, holidays = {}) {
    if (reset == null || reset <= now) return null;
    return quotaBaseline(reset, duration, workingHours, holidays)?.remainingAt(now) ?? null;
  }

  function stateFor(remaining, reset = null, duration = null, now = Date.now() / 1000, workingHours = defaultWorkingHours, holidays = {}) {
    const baseline = reset > now ? quotaBaseline(reset, duration, workingHours, holidays) : null;
    if (baseline) {
      const value = clamp(remaining);
      if (value <= 0) return 'empty';
      if (!baseline.hasWorkingTime) return 'healthy';
      const point = baseline.pointAt(now);
      const tolerance = 1e-9;
      if (value < point.critical - tolerance) return 'empty';
      if (value < point.warning - tolerance) return 'warning';
      if (value > point.surplus + tolerance) return 'surplus';
      if (value > point.comfortable + tolerance) return 'comfortable';
      return 'healthy';
    }
    if (remaining >= 75) return 'healthy';
    if (remaining >= 45) return 'warning';
    if (remaining >= 20) return 'low';
    return 'empty';
  }

  function metricState(metric, now = Date.now() / 1000, workingHours = defaultWorkingHours, holidays = {}) {
    if (metric.isUnlimited) return 'healthy';
    return stateFor(100 - metric.usedPercent, metric.resetsAt, windowDuration(metric.id, metric.title), now, workingHours, holidays);
  }

  function projectHistory(rows, duration, isCurrent, now, workingHours, rangeStart = null, holidays = {}) {
    const latest = rows[rows.length - 1];
    const observedEnd = latest?.sampled_at ?? now;
    const nextReset = isCurrent && latest && !latest.unlimited && Number.isFinite(latest.used) &&
      latest.resets_at > Math.max(now, observedEnd) ? latest.resets_at : null;
    const start = rangeStart ?? rows[0]?.sampled_at ?? now;
    const rangeEnd = rangeStart == null ? nextReset ?? observedEnd : now + (now - rangeStart);
    const end = Math.max(start + 1, Math.min(rangeEnd, nextReset ?? Infinity));
    const periods = [], segments = [];
    let run = [];
    function finish(periodEnd) {
      if (run.length === 0) return;
      segments.push(run);
      const from = Math.max(start, run[0].sampled_at);
      const reset = run[run.length - 1].resets_at;
      const to = Math.min(reset, periodEnd, end);
      if (to > from) {
        const baseline = quotaBaseline(reset, duration, workingHours, holidays);
        if (baseline?.hasWorkingTime) periods.push(baseline.points(from, to));
      }
      run = [];
    }
    for (const row of rows) {
      const numeric = !row.unlimited && Number.isFinite(row.used);
      if (row.event === 'reset' || !numeric) finish(row.sampled_at);
      if (numeric) run.push(row);
    }
    finish(nextReset == null ? observedEnd : end);
    return {start, end, observedEnd, nextReset, periods, segments};
  }

  function accountBadges(provider, planType, spaceLabel) {
    // Codex 的工作区标签已包含套餐名，planType 保留给用量窗口规则。
    const plan = planType?.trim(), space = spaceLabel?.trim();
    const labels = provider === 'codex' ? [space || plan] : [plan, space];
    return [...new Set(labels.filter(Boolean))];
  }

  function compactRemainingLabel(value) {
    return value.trim().replace(/ \/ /g, '/').replace(/ monthly credits left$/i, ' left');
  }

  function resetLabel(reset, now = Date.now() / 1000) {
    if (reset == null) return '';
    const delta = reset - now;
    let seconds = Math.floor(Math.abs(delta));
    const pieces = [];
    for (const [size, unit] of [[86400, 'day'], [3600, 'hr'], [60, 'min'], [1, 'sec']]) {
      const amount = Math.floor(seconds / size);
      if (amount) {
        pieces.push(`${amount} ${unit === 'day' && amount !== 1 ? 'days' : unit}`);
        seconds %= size;
      }
      if (pieces.length === 2) break;
    }
    const relative = pieces.length ? pieces.join(', ') + (delta < 0 ? ' ago' : '') : 'now';
    const time = new Date(reset * 1000).toLocaleTimeString(undefined, {hour: '2-digit', minute: '2-digit', hour12: false});
    return `Resets ${relative} at ${time}`;
  }

  function availableCredits(resetCredits) {
    return (resetCredits?.credits || []).filter(credit => credit.status.trim().toLowerCase() === 'available')
      .sort((a, b) => (a.expiresAt ?? Infinity) - (b.expiresAt ?? Infinity) || a.idSuffix.localeCompare(b.idSuffix));
  }

  function completeAggregates(snapshots) {
    if (snapshots.length <= 1 || snapshots.some(snapshot => !snapshot)) return [];
    const normalize = title => title.trim().replace(/\s+/g, ' ').toLowerCase();
    return snapshots[0].metrics.filter(metric => metric.participatesInOverallQuotaStatus !== false).flatMap(first => {
      const matches = snapshots.map(snapshot => snapshot.metrics.find(metric => metric.id === first.id && normalize(metric.title) === normalize(first.title)));
      if (matches.some(metric => !metric)) return [];
      const remaining = matches.reduce((sum, metric) => sum + clamp(100 - metric.usedPercent), 0) / snapshots.length;
      const resets = matches.map(metric => metric.resetsAt).filter(value => value != null);
      return [{...first, usedPercent: 100 - remaining, remainingPercent: remaining,
        isUnlimited: matches.some(metric => metric.isUnlimited), resetsAt: resets.length ? Math.min(...resets) : null}];
    });
  }

  const api = {ranks, calendarDays, windowDuration, weekdays, defaultWorkingHours, normalizeWorkingHours,
    baselineRemainingPercent, stateFor, metricState, projectHistory,
    accountBadges, compactRemainingLabel, resetLabel, availableCredits, completeAggregates};
  globalThis.AgentBarQuotaDisplay = api;
  if (typeof module !== 'undefined') module.exports = api;
})();
