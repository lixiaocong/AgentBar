'use strict';

const $ = id => document.getElementById(id);
const names = {codex: 'Codex', githubCopilot: 'GitHub Copilot', gemini: 'Gemini', claude: 'Claude', zai: 'Z.ai', junie: 'Junie'};
const providerStyles = {
  codex: ['OPENAI', 'Codex'], githubCopilot: ['GITHUB', 'Copilot'], gemini: ['GOOGLE', 'Gemini'],
  claude: ['ANTHROPIC', 'Claude'], zai: ['Z.AI', 'GLM'], junie: ['JETBRAINS', 'Junie']
};
const Q = AgentBarQuotaDisplay;
const escapeHTML = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));
const fmt = new Intl.NumberFormat('zh-CN');
const date = value => value ? new Date(value * 1000).toLocaleString('zh-CN', {hour12: false}) : '—';
const workingHoursKey = 'agentbar.workingHours';
let workingHours = Q.defaultWorkingHours;
try { workingHours = Q.normalizeWorkingHours(JSON.parse(localStorage.getItem(workingHoursKey))); } catch (_) {}
let currentState = null;
let view = 'overview';
let range = 'day';
let authenticated = false;
let stateRequest = null;
let historyRequest = 0;
let historyData = null;
let historyHover = null;
let clockOffset = 0;
const nowSeconds = () => (Date.now() + clockOffset) / 1000;
const providerIcon = provider => `<img src="/provider-logos/${escapeHTML(provider)}.svg" alt="" width="22" height="22">`;

async function api(path, body) {
  const response = await fetch(path, {
    credentials: 'same-origin', cache: 'no-store',
    ...(body !== undefined ? {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body)} : {})
  });
  const data = await response.json();
  if (!response.ok) {
    if (response.status === 401 && path !== '/api/session') showLogin();
    throw new Error(data.error || '服务器请求失败');
  }
  return data;
}

function showLogin() {
  authenticated = false;
  closeHistoryPicker();
  stateRequest = null;
  historyRequest++;
  historyHover = null;
  $('dashboard').hidden = true;
  $('login').hidden = false;
  if ($('account-dialog').open) $('account-dialog').close();
  if ($('holiday-picker').open) $('holiday-picker').close();
  if ($('working-hours-dialog').open) $('working-hours-dialog').close();
  if ($('delete-history-dialog').open) $('delete-history-dialog').close();
}

function notice(message) {
  $('notice').textContent = message;
  $('notice').hidden = !message;
}

function quotaBar(metric, now) {
  const remaining = metric.isUnlimited ? 100 : Math.max(0, 100 - metric.usedPercent);
  const baseline = metric.isUnlimited ? null : Q.baselineRemainingPercent(metric.resetsAt, Q.windowDuration(metric.id, metric.title), now, workingHours, holidayDays);
  return `<div class="progress" role="meter" aria-label="${escapeHTML(metric.title)}剩余配额" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${remaining}" aria-valuetext="${metric.isUnlimited ? 'Unlimited' : `${remaining.toFixed(1)}% left`}">
    <div class="progress-track"><div class="progress-fill" data-width="${remaining}"></div></div>
    ${baseline == null ? '' : `<span class="quota-baseline" data-baseline="${baseline}" title="基准 ${baseline.toFixed(1)}% · 按剩余工作时段计算"></span>`}</div>`;
}

function metricState(metric, now) {
  return Q.metricState(metric, now, workingHours, holidayDays);
}

function renderMetric(metric, now) {
  return `<div class="metric quota-scope" data-state="${metricState(metric, now)}"><div class="metric-heading"><span class="metric-title" title="${escapeHTML(metric.title)}">${escapeHTML(metric.title)}</span><strong class="metric-value">${escapeHTML(Q.compactRemainingLabel(metric.remainingLabel))}</strong></div>
    ${quotaBar(metric, now)}<div class="metric-meta"><span>${escapeHTML(metric.usedLabel)}</span>${metric.resetsAt == null ? '' : `<span data-reset-at="${metric.resetsAt}" title="${escapeHTML(date(metric.resetsAt))}">${escapeHTML(Q.resetLabel(metric.resetsAt, now))}</span>`}</div></div>`;
}

function highlightMetric(snapshot) {
  return (snapshot?.metrics || []).filter(metric => metric.participatesInOverallQuotaStatus !== false)
    .reduce((worst, metric) => !worst || metric.usedPercent > worst.usedPercent ? metric : worst, null);
}

function renderResetCredits(resetCredits) {
  if (!resetCredits) return '';
  const credits = Q.availableCredits(resetCredits);
  const count = Math.max(resetCredits.availableCount, credits.length);
  if (count <= 0) return '';
  const creditDate = value => value == null ? 'No expiration' : new Date(value * 1000).toLocaleString(undefined, {dateStyle: 'medium', timeStyle: 'short', hour12: false});
  return `<section class="reset-credits" aria-label="Codex reset credits"><div class="reset-credit-heading"><strong>${count} ${count === 1 ? 'reset' : 'resets'} available</strong>${credits[0]?.expiresAt == null ? '' : `<span>Next ${escapeHTML(creditDate(credits[0].expiresAt))}</span>`}</div>
    ${credits.slice(0, 3).map((credit, index) => `<div class="reset-credit-row"><span>Reset ${index + 1}</span><time ${credit.expiresAt == null ? '' : `datetime="${new Date(credit.expiresAt * 1000).toISOString()}"`}>${escapeHTML(creditDate(credit.expiresAt))}</time></div>`).join('')}</section>`;
}

function renderAccount(account, now) {
  const snap = account.snapshot;
  const highlight = highlightMetric(snap);
  const state = account.error ? 'empty' : highlight ? metricState(highlight, now) : 'neutral';
  const badges = Q.accountBadges(account.provider, snap?.planType, snap?.spaceLabel || account.space);
  if (!badges.length && !snap?.metrics.length) badges.push(snap ? 'Ready' : account.needsLogin ? '待登录' : account.error ? 'Error' : 'Loading');
  return `<article class="account-card quota-scope" data-provider="${account.provider}" data-state="${state}"><div class="card-header" title="${snap ? `更新于 ${escapeHTML(date(snap.updatedAt))}` : '尚无成功采样'}"><div class="card-identity"><div class="account-badges">${badges.map(badge => `<span class="plan-pill">${escapeHTML(badge)}</span>`).join('')}</div><h3 class="account-label" title="${escapeHTML(snap?.accountLabel || account.label)}">${escapeHTML(snap?.accountLabel || account.label)}</h3></div><button class="stop-sampling" data-key="${account.key}" aria-label="停止采样 ${escapeHTML(account.label)}" title="从概览中隐藏，保留登录凭据和历史记录">停止采样</button></div>
    ${account.error ? `<p class="card-error error">${escapeHTML(account.error)}${snap ? ' 当前展示上次成功的结果。' : ''}</p>` : ''}
    ${account.needsLogin ? `<button class="secondary reauthorize" data-key="${account.key}">${usesToken(account.provider) ? '更新令牌' : '浏览器登录'}</button>` : ''}
    ${account.historyError ? `<p class="card-error error">${escapeHTML(account.historyError)}</p>` : ''}
    <div class="metrics">${snap ? (snap.metrics.length ? snap.metrics.map(metric => renderMetric(metric, now)).join('') : `<p class="hint">${escapeHTML(snap.sourceSummary)}</p>`) : account.error ? '' : '<p class="hint">等待服务器采样…</p>'}</div>
    ${renderResetCredits(snap?.resetCredits)}</article>`;
}

function renderProvider(provider, accounts, now) {
  const snapshots = accounts.map(account => account.snapshot);
  const aggregates = Q.completeAggregates(snapshots).slice(0, 2);
  const highlight = snapshots.map(highlightMetric).filter(Boolean).sort((a, b) => b.usedPercent - a.usedPercent)[0];
  let state = highlight ? metricState(highlight, now) : 'neutral';
  if (aggregates.length) state = aggregates.map(metric => metricState(metric, now)).sort((a, b) => Q.ranks[b] - Q.ranks[a])[0];
  if (accounts.some(account => account.error)) state = 'empty';
  const [eyebrow, title] = providerStyles[provider];
  const summary = aggregates.length ? `<span class="summary-caption">TOTAL LEFT</span>${aggregates.map(metric => `<div class="provider-total quota-scope" data-state="${metricState(metric, now)}"><div><span title="${escapeHTML(metric.title)}">${escapeHTML(metric.title.replace(/(\d+) (day|hour|minute)s? window/ig, (_, count, unit) => count + unit[0]))}</span><strong>${metric.isUnlimited ? 'Unlimited' : `${Number(metric.remainingPercent.toFixed(2))}%`}</strong></div>${quotaBar(metric, now)}</div>`).join('')}` :
    `<strong class="provider-remaining">${highlight ? `${Math.round(100 - highlight.usedPercent)}%` : snapshots.some(Boolean) ? 'Ready' : accounts.some(account => account.error) ? '!' : '…'}</strong><span class="summary-caption">${highlight ? 'remaining' : snapshots.some(Boolean) ? 'linked' : accounts.some(account => account.error) ? 'error' : 'loading'}</span>`;
  return `<section class="provider-column quota-scope" data-provider="${provider}" data-state="${state}" aria-label="${escapeHTML(title)}"><header class="provider-header"><div class="provider-icon">${providerIcon(provider)}</div><div class="provider-identity"><span class="provider-eyebrow">${eyebrow}</span><h3>${title}</h3><span class="provider-account-count">${accounts.length} ${accounts.length === 1 ? 'account' : 'accounts'}</span></div><div class="provider-summary">${summary}</div></header>${accounts.map(account => renderAccount(account, now)).join('')}</section>`;
}

function applyQuotaBars() {
  document.querySelectorAll('[data-width]').forEach(element => { element.style.width = `${Number(element.dataset.width)}%`; });
  document.querySelectorAll('[data-baseline]').forEach(element => { element.style.left = `${Math.min(99.7, Math.max(.3, Number(element.dataset.baseline)))}%`; });
}

function renderState(state) {
  currentState = state;
  clockOffset = state.serverTime * 1000 - Date.now();
  const accounts = state.accounts;
  const errors = accounts.filter(account => account.error).length;
  const waitingForLogin = accounts.length && accounts.every(account => account.needsLogin);
  $('account-count').textContent = accounts.length;
  $('account-badge').textContent = accounts.length;
  $('sample-count').textContent = state.history ? fmt.format(state.history.sampleCount) : '—';
  $('sample-count').title = state.history?.oldestSampleAt ? `开始于 ${date(state.history.oldestSampleAt)}` : '等待首次采样';
  $('sampling-state').textContent = waitingForLogin ? '等待登录' : accounts.length ? (errors === accounts.length ? '采样异常' : errors ? '部分异常' : '持续记录中') : '等待添加';
  $('sampling-state').title = `每 ${state.interval} 秒查询 · ${errors ? `${errors} 个账户异常` : '服务端独立采样'}`;
  notice(state.errors.join(' '));
  renderAccounts(accounts);
}

function renderAccounts(accounts) {
  const now = nowSeconds();
  const providers = [...new Set(accounts.map(account => account.provider))];
  $('account-grid').innerHTML = accounts.length ? providers.map(provider => renderProvider(provider, accounts.filter(account => account.provider === provider), now)).join('') :
    `<div class="empty-state"><div class="empty-icon" aria-hidden="true">▥</div><h2>把你的 Agent 加进来</h2><p>登录账户后，服务器会持续记录用量。</p><button id="empty-add" class="primary">＋ 添加第一个账户</button></div>`;
  applyQuotaBars();
}

async function update() {
  const request = api('/api/state');
  stateRequest = request;
  try {
    const state = await request;
    if (request !== stateRequest) return;
    authenticated = true;
    $('login').hidden = true;
    $('dashboard').hidden = false;
    renderState(state);
    refreshHolidays();
    if (view === 'history') await loadHistoryAccounts();
  } catch (error) {
    if (request !== stateRequest) return;
    if (authenticated) notice('连接失败，页面暂时保留上次结果。' + error.message);
    else if ($('login').hidden) showLogin();
  } finally {
    if (request === stateRequest) stateRequest = null;
  }
}

const accountDialog = $('account-dialog');
const usesToken = provider => provider === 'zai' || provider === 'junie';
let activeLogin = null;
let pollTimer;

function cancelLogin() {
  clearTimeout(pollTimer);
  const loginId = activeLogin?.loginId;
  activeLogin = null;
  $('provider-value').value = '';
  $('device-code').textContent = '';
  $('authorize').removeAttribute('href');
  if (loginId && authenticated) api('/api/login/cancel', {loginId}).catch(() => {});
}

async function openAccounts() {
  cancelLogin();
  $('dialog-title').textContent = '添加账户';
  $('account-error').textContent = '';
  $('provider-login').hidden = true;
  $('account-picker').hidden = false;
  $('saved-accounts').hidden = true;
  if (!accountDialog.open) accountDialog.showModal();
  try {
    const result = await api('/api/available-accounts');
    const saved = result.accounts.filter(account => !account.selected);
    $('available-accounts').innerHTML = saved.map(account =>
      `<button class="provider-choice" data-restore="${account.key}">${providerIcon(account.provider)}
        <strong>${escapeHTML(account.label)}${account.space ? ` · ${escapeHTML(account.space)}` : ''}</strong><span>恢复采样</span></button>`
    ).join('');
    $('saved-accounts').hidden = !saved.length;
  } catch (error) {
    if (!activeLogin) $('account-error').textContent = error.message;
  }
}

function loginFailed(flow, error) {
  if (flow !== activeLogin) return;
  $('account-error').textContent = error.message;
  $('retry-login').hidden = false;
  $('provider-status').textContent = '';
  $('device-code-row').hidden = true;
  $('authorize').hidden = true;
  $('provider-form').hidden = true;
}

async function startLogin(provider, account, method) {
  cancelLogin();
  const flow = {provider, account, method};
  activeLogin = flow;
  const token = usesToken(provider);
  const name = names[provider];
  $('account-picker').hidden = true;
  $('provider-login').hidden = false;
  $('dialog-title').textContent = (token ? '添加 ' : '登录 ') + name;
  $('login-target').hidden = !account;
  $('login-target').textContent = [account?.label, account?.space].filter(Boolean).join(' · ');
  $('account-error').textContent = '';
  $('provider-status').textContent = token ? '' : '正在准备登录…';
  $('authorize').hidden = true;
  $('device-code-row').hidden = true;
  $('provider-form').hidden = !token;
  $('finish-login').disabled = false;
  $('finish-login').textContent = token ? '保存账户' : '完成登录';
  $('switch-login').hidden = provider !== 'codex';
  $('switch-login').textContent = method === 'browser' ? '改用设备码' : '改用登录链接';
  $('retry-login').hidden = true;
  if (!accountDialog.open) accountDialog.showModal();
  if (token) {
    $('provider-label').textContent = provider === 'zai' ? 'Z.ai Coding Plan 令牌' : 'Junie API 令牌';
    $('provider-value').placeholder = '粘贴令牌';
    $('provider-value').focus();
    return;
  }
  try {
    const result = await api('/api/login/start', {provider, method, accountKey: account?.key});
    if (flow !== activeLogin) {
      await api('/api/login/cancel', {loginId: result.loginId});
      return;
    }
    flow.loginId = result.loginId;
    $('authorize').href = result.authorizationUrl;
    $('authorize').textContent = `前往 ${provider === 'githubCopilot' ? 'GitHub' : name} 登录 ↗`;
    $('authorize').hidden = false;
    if (result.userCode) {
      $('provider-status').textContent = '在新标签页登录并输入设备码。授权完成后自动开始采样。';
      $('device-code').textContent = result.userCode;
      $('copy-code').textContent = '复制';
      $('device-code-row').hidden = false;
      pollTimer = setTimeout(() => finishLogin(flow), result.interval * 1000);
    } else {
      $('provider-status').textContent = `登录授权后，复制地址栏中以 ${result.callbackUrl} 开头的完整网址。即使回调页面无法打开，也可以复制。`;
      $('provider-label').textContent = '回调网址';
      $('provider-value').placeholder = `${result.callbackUrl}?…`;
      $('provider-form').hidden = false;
    }
    $('authorize').focus();
  } catch (error) { loginFailed(flow, error); }
}

async function finishLogin(flow) {
  if (!flow || flow !== activeLogin) return;
  const value = $('provider-value').value.trim();
  $('provider-value').value = '';
  $('finish-login').disabled = true;
  $('account-error').textContent = '';
  try {
    const result = usesToken(flow.provider)
      ? await api('/api/login/token', {provider: flow.provider, token: value, accountKey: flow.account?.key})
      : await api('/api/login/complete', {loginId: flow.loginId, callback: value});
    if (flow !== activeLogin) return;
    if (result.pending) {
      pollTimer = setTimeout(() => finishLogin(flow), result.interval * 1000);
      return;
    }
    flow.loginId = null;
    accountDialog.close();
    await update();
  } catch (error) {
    if (flow !== activeLogin) return;
    if ($('provider-form').hidden) loginFailed(flow, error);
    else {
      $('account-error').textContent = error.message;
      $('retry-login').hidden = usesToken(flow.provider);
      $('finish-login').disabled = false;
      $('provider-value').focus();
    }
  }
}

$('login-providers').innerHTML = Object.entries(names).map(([provider, name]) =>
  `<button class="provider-choice" data-login="${provider}">${providerIcon(provider)}<strong>${escapeHTML(name)}</strong>
    <span>${usesToken(provider) ? '添加令牌' : '浏览器登录'} ›</span></button>`
).join('');
$('login-providers').addEventListener('click', event => {
  const button = event.target.closest('[data-login]');
  if (button) startLogin(button.dataset.login);
});
$('available-accounts').addEventListener('click', async event => {
  const button = event.target.closest('[data-restore]');
  if (!button) return;
  button.disabled = true;
  try {
    await api('/api/accounts', {key: button.dataset.restore, enabled: true});
    accountDialog.close();
    await update();
  } catch (error) {
    $('account-error').textContent = error.message;
    button.disabled = false;
  }
});
$('copy-code').addEventListener('click', async () => {
  const code = $('device-code');
  try {
    await navigator.clipboard.writeText(code.textContent);
    $('copy-code').textContent = '已复制';
  } catch (_) {
    // 通过内网 HTTP 访问时，浏览器可能只允许用户手动复制选中文字。
    window.getSelection().selectAllChildren(code);
    $('copy-code').textContent = document.execCommand('copy') ? '已复制' : '已选中';
  }
});
$('provider-form').addEventListener('submit', event => {
  event.preventDefault();
  finishLogin(activeLogin);
});
$('switch-login').addEventListener('click', () => {
  const {provider, account, method} = activeLogin;
  startLogin(provider, account, method === 'browser' ? 'device' : 'browser');
});
$('retry-login').addEventListener('click', () => {
  const {provider, account, method} = activeLogin;
  startLogin(provider, account, method);
});
$('back-to-providers').addEventListener('click', openAccounts);
$('close-dialog').addEventListener('click', () => accountDialog.close());
accountDialog.addEventListener('close', cancelLogin);

function setView(next) {
  view = next;
  closeHistoryPicker();
  if (next !== 'history') historyHover = null;
  $('overview').hidden = next !== 'overview';
  $('history').hidden = next !== 'history';
  $('nav-overview').classList.toggle('active', next === 'overview');
  $('nav-history').classList.toggle('active', next === 'history');
  $('page-title').textContent = next === 'overview' ? '用量概览' : '用量历史';
  $('page-subtitle').textContent = next === 'overview' ? '关注剩余额度，把精力留给开发。' : '每一次用量变化，都有迹可循。';
  if (next === 'history') loadHistoryAccounts().catch(error => notice(error.message));
}

const historyPicker = $('history-picker');
const historySwitch = $('history-account');
const historyOptions = $('history-options');
let historyAccounts = [];
let historyAccount = null;

function historyIdentity(account) {
  const {provider, label, detail, status} = account;
  return `<span class="provider-icon">${providerIcon(provider)}</span>
    <span class="history-name">
      <strong>${escapeHTML(label)}</strong>
      <span class="history-details"><span>${escapeHTML(detail)}</span>${status ? `<span class="history-status">${status}</span>` : ''}</span>
    </span>`;
}

function closeHistoryPicker() {
  historySwitch.setAttribute('aria-expanded', 'false');
  historyOptions.hidden = true;
}

function openHistoryPicker() {
  if (historyAccounts.length < 2) return;
  historyOptions.innerHTML = historyAccounts.map(account =>
    `<button class="history-identity" role="option" tabindex="-1" aria-selected="${account.key === historyAccount.key}" data-key="${escapeHTML(account.key)}">
      ${historyIdentity(account)}
      <svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d="m3 8 3.2 3.2L13 4.5"/>
      </svg>
    </button>`).join('');
  historyOptions.hidden = false;
  historySwitch.setAttribute('aria-expanded', 'true');
  historyOptions.querySelector('[aria-selected="true"]').focus();
}

function selectHistoryAccount(account) {
  if (account?.key !== historyAccount?.key) {
    historyHover = historyData = null;
    $('history-charts').replaceChildren();
    closeHistoryPicker();
  }
  if (account?.description !== historyAccount?.description) {
    $('history-current').innerHTML = account ? historyIdentity(account) : '';
    $('history-current').title = account?.description || '';
  }
  historyAccount = account;
  $('history-controls').hidden = !account;
  $('delete-history').disabled = !account;
  historySwitch.hidden = historyAccounts.length < 2;
  if (historySwitch.hidden) closeHistoryPicker();
}

historySwitch.addEventListener('click', () => historyOptions.hidden ? openHistoryPicker() : closeHistoryPicker());
historyOptions.addEventListener('click', event => {
  const key = event.target.closest('[role="option"]')?.dataset.key;
  const account = historyAccounts.find(item => item.key === key);
  closeHistoryPicker();
  historySwitch.focus();
  if (!account || account.key === historyAccount.key) return;
  selectHistoryAccount(account);
  loadHistory().catch(error => notice(error.message));
});
historyPicker.addEventListener('keydown', event => {
  if (event.key === 'Escape' && !historyOptions.hidden) {
    closeHistoryPicker();
    historySwitch.focus();
    return;
  }
  if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
  event.preventDefault();
  if (historyOptions.hidden) return openHistoryPicker();
  const items = Array.from(historyOptions.children);
  const index = items.indexOf(document.activeElement);
  const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 :
    (index + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
  items[next].focus();
});
document.addEventListener('pointerdown', event => {
  if (!historyOptions.hidden && !historyPicker.contains(event.target)) closeHistoryPicker();
});
historyPicker.addEventListener('focusout', event => {
  if (event.relatedTarget && !historyPicker.contains(event.relatedTarget)) closeHistoryPicker();
});

async function loadHistoryAccounts() {
  const requestId = ++historyRequest;
  const accounts = await api('/api/history/accounts');
  if (requestId !== historyRequest || view !== 'history') return;
  const active = new Map(currentState?.accounts.map(account => [account.key, account]) || []);
  const details = accounts.map(account =>
    [names[account.provider], account.spaceLabel || account.space || account.plan].filter(Boolean).join(' · '));
  historyAccounts = accounts.map((account, index) => {
    const current = active.get(account.key);
    const status = !current ? '已停止采样' : current.needsLogin ? '待登录' : '';
    const duplicate = accounts.some((other, i) => i !== index && other.label === account.label && details[i] === details[index]);
    const label = duplicate ? `${account.label} · ${account.key.slice(0, 6)}` : account.label;
    const detail = details[index];
    return {key: account.key, provider: account.provider, label, detail, status,
      description: [label, detail, status].filter(Boolean).join(' · ')};
  });
  selectHistoryAccount(historyAccounts.find(item => item.key === historyAccount?.key) || historyAccounts[0]);
  if (!accounts.length) {
    $('history-charts').innerHTML = '<div class="empty-state"><h2>暂无用量历史</h2><p>下次成功采样后，新的记录会显示在这里。</p></div>';
    return;
  }
  await loadHistory();
}

const deleteDialog = $('delete-history-dialog');
const confirmDelete = $('confirm-delete-history');
const cancelDelete = $('cancel-delete-history');
let deletionTarget = null;

$('delete-history').addEventListener('click', async () => {
  if (!historyAccount || deleteDialog.open) return;
  // 确认操作始终绑定打开对话框时的账户。
  const target = {key: historyAccount.key};
  deletionTarget = target;
  const active = currentState.accounts.find(account => account.key === target.key);
  $('delete-history-target').innerHTML = historyIdentity(historyAccount);
  $('delete-history-counts').textContent = '正在统计全部历史…';
  $('delete-history-note').textContent = '登录凭据会保留。' + (active
    ? '下次成功采样后将重新记录。' : '恢复采样后才会产生新记录。');
  $('delete-history-error').textContent = '';
  confirmDelete.disabled = true;
  deleteDialog.showModal();
  try {
    const counts = await api(`/api/history/summary?account=${encodeURIComponent(target.key)}`);
    if (target !== deletionTarget) return;
    $('delete-history-counts').textContent = counts.sampleCount
      ? `当前共 ${fmt.format(counts.windowCount)} 个配额窗口、${fmt.format(counts.sampleCount)} 条记录。将删除所有时间范围内的用量历史，无法撤销。`
      : '该账户已没有历史记录。';
    confirmDelete.disabled = !counts.sampleCount;
  } catch (error) {
    if (target !== deletionTarget) return;
    $('delete-history-counts').textContent = '';
    $('delete-history-error').textContent = error.message;
  }
});
cancelDelete.addEventListener('click', () => deleteDialog.close());
deleteDialog.addEventListener('cancel', event => { if (cancelDelete.disabled) event.preventDefault(); });
deleteDialog.addEventListener('close', () => { deletionTarget = null; });
confirmDelete.addEventListener('click', async () => {
  if (!deletionTarget || confirmDelete.disabled) return;
  confirmDelete.disabled = cancelDelete.disabled = true;
  confirmDelete.textContent = '正在删除…';
  $('delete-history-error').textContent = '';
  try {
    await api('/api/history/delete', deletionTarget);
    deleteDialog.close();
    historyRequest++;
    selectHistoryAccount(null);
    await update();
  } catch (error) {
    $('delete-history-error').textContent = error.message;
    confirmDelete.disabled = false;
  } finally {
    cancelDelete.disabled = false;
    confirmDelete.textContent = '删除历史';
  }
});

const budgetBands = [
  ['surplus', '慢超过 3h', p => p.surplus, () => 100],
  ['comfortable', '慢 1–3h', p => p.comfortable, p => p.surplus],
  ['healthy', '符合进度', p => p.warning, p => p.comfortable],
  ['warning', '快 1–3h', p => p.critical, p => p.warning],
  ['empty', '快超过 3h', () => 0, p => p.critical],
];

function historyChart(window, now, rangeStart, width) {
  const rows = window.samples;
  const {start, end, observedEnd, nextReset, periods, segments} = Q.projectHistory(
    rows, window.duration, window.isCurrent, now, workingHours, rangeStart, holidayDays);
  const latest = rows[rows.length - 1];
  const remaining = latest && Number.isFinite(latest.used) ? 100 - latest.used / 100 : null;
  const color = latest?.unlimited ? 'healthy' : Q.stateFor(remaining, latest?.resets_at, window.duration,
    window.isCurrent ? now : latest?.sampled_at, workingHours, holidayDays);
  const heading = `<article class="chart-card"><div class="chart-heading"><div><h3>${escapeHTML(window.title)}</h3>
    ${window.isCurrent ? '' : '<span class="history-reset">已停止报告</span>'}
    ${nextReset == null ? '' : `<span class="history-reset" data-reset-at="${nextReset}" title="${escapeHTML(date(nextReset))}">${escapeHTML(Q.resetLabel(nextReset, nowSeconds()))}</span>`}</div>
    <div class="chart-summary"><small${latest ? ` title="最近记录：${escapeHTML(date(latest.recorded_at ?? latest.sampled_at))}"` : ''}>${fmt.format(window.sampleCount)} 条记录</small>
    ${latest?.unlimited || remaining != null ? `<strong data-state="${color}">${latest.unlimited ? 'Unlimited' : `${Math.round(remaining)}% left`}</strong>` : ''}</div></div>`;
  if (!segments.length) {
    return `${heading}<p class="hint">${latest?.unlimited ? '此时间范围内配额不限。' : '此时间范围内没有记录。'}</p></article>`;
  }
  const W = Math.max(200, width);
  const H = Math.round(Math.max(180, Math.min(320, globalThis.innerHeight * .3)));
  const left = 45, right = 12, top = 38;
  const span = end - start;
  const multiDay = span > 2 * 86400;
  const bottom = multiDay ? 41 : 28;
  const x = t => left + Math.max(0, Math.min(1, (t - start) / span)) * (W - left - right);
  const y = used => top + Math.min(100, Math.max(0, used / 100)) / 100 * (H - top - bottom);
  const days = Q.calendarDays(start, end, holidayDays);
  const today = Q.calendarDays(now, now + 1)[0]?.date;
  const dayBands = days.map(day => {
    const dayWidth = x(day.end) - x(day.start);
    const isToday = day.date === today;
    const label = dayWidth >= 100 ? `${day.label} ${day.weekday}${isToday ? ' · 今天' : ''}` :
      dayWidth >= 65 ? `${day.label} ${isToday ? '今天' : day.weekday}` :
      dayWidth >= 34 ? day.label : dayWidth >= 18 ? String(Number(day.date.slice(-2))) : '';
    return `<g class="chart-day${isToday ? ' chart-day-today' : ''}" data-date="${day.date}" data-day-type="${day.isOffDay ? 'weekend' : 'weekday'}"><title>${day.date} ${day.weekday} · ${day.holiday === true ? '节假日' : day.holiday === false ? '调休补班' : day.isWeekend ? '周末' : '工作日'}${isToday ? ' · 今天' : ''}</title>
      <rect class="chart-day-band" x="${x(day.start)}" y="6" width="${dayWidth}" height="${H - bottom - 6}"/>
      <rect class="chart-day-header" x="${x(day.start)}" y="6" width="${dayWidth}" height="24"/>
      ${label ? `<text class="chart-day-label" x="${x(day.start) + dayWidth / 2}" y="22" text-anchor="middle">${escapeHTML(label)}</text>` : ''}</g>`;
  }).join('');
  const dayBoundaries = days.slice(1).map(day => `<line class="chart-day-boundary" x1="${x(day.start)}" x2="${x(day.start)}" y1="6" y2="${H - bottom}"/>`).join('');
  const point = (row, className = 'chart-point') => `<circle class="${className}" cx="${x(row.sampled_at)}" cy="${y(row.used)}" r="3"/>`;
  const usage = segments.map(segment => {
    if (segment.length === 1) return point(segment[0]);
    const observed = segment.filter(row => !row.tail);
    const line = observed.map((row, index) => `${index ? 'L' : 'M'} ${x(row.sampled_at)} ${y(row.used)}`).join(' ');
    const last = segment[segment.length - 1];
    const carried = last.tail ? `<path class="chart-line chart-carried-line" d="M ${x(segment[segment.length - 2].sampled_at)} ${y(last.used)} H ${x(last.sampled_at)}"/>` : '';
    return (observed.length === 1 ? point(observed[0]) : `<path class="chart-line" d="${line}"/>`) + carried;
  }).join('');
  const remainingY = value => y((100 - value) * 100);
  const budget = periods.map(points => {
    const curve = (points, value) => points.map(p => `${x(p.time)},${remainingY(value(p))}`).join(' ');
    const reverse = [...points].reverse();
    const areas = budgetBands.map(([state, , lower, upper]) =>
      `<polygon class="chart-budget-band" data-state="${state}" points="${curve(points, upper)} ${curve(reverse, lower)}"/>`).join('');
    return areas + `<polyline class="chart-budget-boundary" data-state="warning" points="${curve(points, p => p.warning)}"/>
      <polyline class="chart-budget-boundary" data-state="empty" points="${curve(points, p => p.critical)}"/>
      <polyline class="chart-budget-baseline" points="${curve(points, p => p.remaining)}"/>`;
  }).join('');
  const grid = [0, 25, 50, 75, 100].map(p => `<line class="chart-grid" x1="${left}" x2="${W - right}" y1="${y((100 - p) * 100)}" y2="${y((100 - p) * 100)}"/><text class="chart-label" x="${left - 8}" y="${y((100 - p) * 100) + 4}" text-anchor="end">${p}%</text>`).join('');
  const resets = rows.filter(row => row.event === 'reset').map(row => `<line class="reset-line" x1="${x(row.sampled_at)}" x2="${x(row.sampled_at)}" y1="${top}" y2="${H - bottom}"><title>已确认重置 ${escapeHTML(date(row.sampled_at))}</title></line>`).join('');
  const observed = rows.find(row => row.sampled_at === (latest.recorded_at ?? latest.sampled_at));
  const observedMarker = end > observedEnd && observed && !observed.unlimited && Number.isFinite(observed.used) ?
    `<line class="chart-observed-line" x1="${x(observed.sampled_at)}" x2="${x(observed.sampled_at)}" y1="${top}" y2="${H - bottom}"/>${point(observed, 'chart-point chart-observed-point')}` : '';
  const tickTimes = multiDay ? [start] : (W < 500 ? [0, .5, 1] : [0, .25, .5, .75, 1]).map(fraction => start + span * fraction);
  if (multiDay) {
    const spacing = span > 300 * 86400 ? 90 : 65;
    for (const day of days.slice(1)) {
      if (day.end > end) break;
      if (x(day.start) - x(tickTimes[tickTimes.length - 1]) >= spacing && x(end) - x(day.start) >= spacing) tickTimes.push(day.start);
    }
    tickTimes.push(end);
  }
  const ticks = tickTimes.map((t, index) => {
    const clock = {hour: '2-digit', minute: '2-digit', hourCycle: 'h23'};
    const options = multiDay ? {month: 'numeric', day: 'numeric', ...(span > 300 * 86400 ? {year: 'numeric'} : {})} :
      {...clock, ...(span < 120 ? {second: '2-digit'} : {})};
    const time = new Date(t * 1000);
    const last = index === tickTimes.length - 1;
    const clockLabel = multiDay && last ? `<tspan x="${x(t)}" dy="13">${escapeHTML(time.toLocaleTimeString('zh-CN', clock))}</tspan>` : '';
    return `<text class="chart-label" x="${x(t)}" y="${H - bottom + 19}" text-anchor="${index === 0 ? 'start' : last ? 'end' : 'middle'}">${escapeHTML(time.toLocaleString('zh-CN', options))}${clockLabel}</text>`;
  }).join('');
  const legend = periods.length ? `<ul class="chart-legend" aria-label="配额消耗速度">${budgetBands.map(([state, label]) =>
    `<li data-state="${state}">${label}</li>`).join('')}</ul>` : '';
  return `${heading}
    <div class="history-plot"><svg class="history-chart${periods.length ? ' has-budget' : ''}" viewBox="0 0 ${W} ${H}" data-start="${start}" data-end="${end}" data-observed-end="${observedEnd}" tabindex="0" role="img" aria-label="${escapeHTML(window.title)}剩余配额历史，可使用左右方向键查看采样点" aria-describedby="history-tooltip-${window.id}"><title>${escapeHTML(window.title)}剩余配额历史</title>${dayBands}${budget}${dayBoundaries}${grid}${usage}${resets}${observedMarker}${ticks}
      <g class="chart-selection" hidden aria-hidden="true"><line class="chart-selection-line" y1="${top}" y2="${H - bottom}"/><circle class="chart-selection-point" r="4"/></g>
      <rect class="chart-hover-surface" x="${left}" y="${top}" width="${W - left - right}" height="${H - top - bottom}"/></svg>
      <div id="history-tooltip-${window.id}" class="chart-tooltip" role="tooltip" aria-live="polite" hidden></div></div>${legend}</article>`;
}

function bindHistoryHover(card, window) {
  const svg = card.querySelector('.history-chart');
  if (!svg) return;
  const plot = card.querySelector('.history-plot');
  const tooltip = card.querySelector('.chart-tooltip');
  const selection = svg.querySelector('.chart-selection');
  const rule = selection.querySelector('line');
  const point = selection.querySelector('circle');
  const surface = svg.querySelector('.chart-hover-surface');
  const bounds = {left: surface.x.baseVal.value, top: surface.y.baseVal.value,
    width: surface.width.baseVal.value, height: surface.height.baseVal.value};
  const start = Number(svg.dataset.start), end = Number(svg.dataset.end);
  const span = end - start;
  const observedX = bounds.left + (Number(svg.dataset.observedEnd) - start) / span * bounds.width;
  const rows = window.samples.filter(row => !row.gap);
  let selected = -1;

  function hide() {
    tooltip.hidden = true;
    selection.setAttribute('hidden', '');
    selected = -1;
    if (svg.isConnected && historyHover?.windowID === window.id) historyHover = null;
  }

  function show(index) {
    const row = rows[index];
    const remaining = Number.isFinite(row.used) ? Math.max(0, 100 - row.used / 100) : null;
    const x = bounds.left + Math.max(0, Math.min(1, (row.sampled_at - start) / span)) * bounds.width;
    const y = remaining == null || row.unlimited ? bounds.top : bounds.top + (100 - remaining) / 100 * bounds.height;
    rule.setAttribute('x1', x); rule.setAttribute('x2', x);
    point.setAttribute('cx', x); point.setAttribute('cy', y);
    point.toggleAttribute('hidden', row.unlimited || remaining == null);
    selection.removeAttribute('hidden');
    tooltip.hidden = false;
    if (selected !== index) {
      const recordedAt = row.recorded_at ?? row.sampled_at;
      tooltip.dataset.state = row.unlimited ? 'healthy' : Q.stateFor(remaining, row.resets_at, window.duration, row.sampled_at, workingHours, holidayDays);
      const value = row.unlimited ? 'Unlimited' : remaining == null ? '—' : `${Number(remaining.toFixed(2))}%`;
      tooltip.innerHTML = `<time datetime="${new Date(recordedAt * 1000).toISOString()}">${escapeHTML(date(recordedAt))}</time>
        <div class="chart-tooltip-value"><span>剩余配额</span><strong>${value}</strong></div>
        <div class="chart-tooltip-labels">${escapeHTML(row.remaining_label || '')}${row.used_label && row.used_label !== row.remaining_label ? `<span>${escapeHTML(row.used_label)}</span>` : ''}</div>
        ${row.resets_at == null ? '' : `<span class="chart-tooltip-carry">计划重置 ${escapeHTML(date(row.resets_at))}</span>`}
        ${row.event === 'reset' ? '<span class="chart-tooltip-carry">已确认重置</span>' : ''}
        ${row.event === 'carry' ? '<span class="chart-tooltip-carry">延续此前采样</span>' : ''}`;
      selected = index;
    }
    const box = svg.getBoundingClientRect();
    const scaleX = box.width / svg.viewBox.baseVal.width;
    const scaleY = box.height / svg.viewBox.baseVal.height;
    const left = x * scaleX + (x < svg.viewBox.baseVal.width / 2 ? 12 : -tooltip.offsetWidth - 12);
    const above = y * scaleY - tooltip.offsetHeight - 12;
    tooltip.style.left = `${Math.max(4, Math.min(plot.clientWidth - tooltip.offsetWidth - 4, left))}px`;
    tooltip.style.top = `${Math.max(4, Math.min(plot.clientHeight - tooltip.offsetHeight - 4, above >= 4 ? above : y * scaleY + 12))}px`;
  }

  function move(clientX, clientY) {
    const box = svg.getBoundingClientRect();
    const x = (clientX - box.left) / box.width * svg.viewBox.baseVal.width;
    const y = (clientY - box.top) / box.height * svg.viewBox.baseVal.height;
    // 浏览器指针和 SVG 坐标有亚像素舍入，端点保留半像素命中容差。
    if (x < bounds.left - .5 || x > observedX + .5 || y < bounds.top - .5 || y > bounds.top + bounds.height + .5) return hide();
    const time = start + Math.max(0, Math.min(1, (x - bounds.left) / bounds.width)) * span;
    const index = rows.reduce((nearest, row, i) => Math.abs(row.sampled_at - time) < Math.abs(rows[nearest].sampled_at - time) ? i : nearest, 0);
    historyHover = {windowID: window.id, clientX, clientY};
    show(index);
  }

  svg.addEventListener('pointermove', event => move(event.clientX, event.clientY));
  svg.addEventListener('pointerdown', event => move(event.clientX, event.clientY));
  svg.addEventListener('pointerleave', event => { if (event.pointerType !== 'touch') hide(); });
  svg.addEventListener('pointercancel', hide);
  svg.addEventListener('blur', hide);
  svg.addEventListener('keydown', event => {
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    if (event.key === 'Escape') return hide();
    if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
    event.preventDefault();
    const index = event.key === 'Home' ? 0 : event.key === 'End' ? rows.length - 1 :
      selected < 0 ? (event.key === 'ArrowLeft' ? rows.length - 1 : 0) : Math.max(0, Math.min(rows.length - 1, selected + (event.key === 'ArrowLeft' ? -1 : 1)));
    historyHover = {windowID: window.id, sampledAt: rows[index].sampled_at};
    show(index);
  });
  if (historyHover?.windowID === window.id) {
    if (historyHover.clientX != null) move(historyHover.clientX, historyHover.clientY);
    else show(rows.reduce((nearest, row, index) => Math.abs(row.sampled_at - historyHover.sampledAt) < Math.abs(rows[nearest].sampled_at - historyHover.sampledAt) ? index : nearest, 0));
  }
}

function renderHistoryCharts(data) {
  const container = $('history-charts');
  const hovered = historyHover;
  const focusedTooltip = document.activeElement?.classList.contains('history-chart')
    ? document.activeElement.getAttribute('aria-describedby') : null;
  if (!data.windows.length) {
    container.innerHTML = '<div class="empty-state"><h2>没有可显示的配额窗口</h2></div>';
    return;
  }
  container.innerHTML = data.windows.map(() => '<article class="chart-card"></article>').join('');
  Array.from(container.children).forEach((card, index) => {
    const style = getComputedStyle(card);
    const width = card.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
    card.outerHTML = historyChart(data.windows[index], data.end, data.start, width);
  });
  // 替换旧 SVG 时 blur 会清掉交互状态；刷新后恢复原来的选点和键盘焦点。
  historyHover = hovered;
  Array.from(container.children).forEach((card, index) => bindHistoryHover(card, data.windows[index]));
  if (focusedTooltip) container.querySelector(`[aria-describedby="${CSS.escape(focusedTooltip)}"]`)?.focus({preventScroll: true});
}

async function loadHistory() {
  const account = historyAccount?.key;
  if (!account) return;
  const requestId = ++historyRequest;
  const data = await api(`/api/history?account=${encodeURIComponent(account)}&range=${range}`);
  if (requestId !== historyRequest || view !== 'history' || historyAccount?.key !== account) return;
  historyData = data;
  refreshHolidays();
  renderHistoryCharts(data);
}

let resizeTimer;
window.addEventListener('resize', () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => {
    if (view === 'history' && historyData) {
      renderHistoryCharts(historyData);
    }
  }, 100);
});

$('login-form').addEventListener('submit', async event => {
  event.preventDefault();
  const button = event.submitter || $('login-form').querySelector('button');
  button.disabled = true;
  $('login-error').textContent = '';
  try {
    await api('/api/session', {key: $('access-key').value});
    $('access-key').value = '';
    await update();
  } catch (error) { $('login-error').textContent = error.message; }
  finally { button.disabled = false; }
});
$('add-account').addEventListener('click', openAccounts);

const holidayKey = 'agentbar.holidays';
let holidaySettings = {enabled: false, country: 'CN', makeup: true};
try {
  const saved = JSON.parse(localStorage.getItem(holidayKey));
  if (/^[A-Z]{2}$/.test(saved?.country)) {
    holidaySettings = {enabled: saved.enabled === true, country: saved.country, makeup: saved.makeup !== false};
  }
} catch (_) {}
let holidayDays = {};
const holidayYears = new Map();
const holidayToggle = $('exclude-holidays');
const holidayCountry = $('holiday-country');
const holidayPicker = $('holiday-picker');
const holidaySearch = $('holiday-search');
const holidayList = $('holiday-countries');
const makeup = $('include-makeup');
let countries = {CN: 'China', US: 'United States'};
const regions = typeof Intl.DisplayNames === 'function' ? new Intl.DisplayNames(['zh-CN'], {type: 'region'}) : null;
const regionName = code => code === 'CN' ? '中国大陆' : regions?.of(code) || countries[code] || code;
let draftCountry = holidaySettings.country;

function applyHolidays() {
  holidayDays = {};
  if (holidaySettings.enabled) {
    // 后一年度的公告可以调整上一年 12 月。按公告顺序合并，避免网络返回顺序影响结果。
    for (const year of [...holidayYears.keys()].sort()) {
      Object.assign(holidayDays, holidayYears.get(year).days);
    }
    if (!holidaySettings.makeup) {
      holidayDays = Object.fromEntries(Object.entries(holidayDays).filter(([, off]) => off));
    }
  }
  if (currentState) renderAccounts(currentState.accounts);
  if (view === 'history' && historyData) renderHistoryCharts(historyData);
  updateHolidayForm();
}

function refreshHolidays() {
  if (!holidaySettings.enabled || !authenticated) return;
  const {country} = holidaySettings;
  const now = nowSeconds();
  const year = new Date(now * 1000).getFullYear();
  let first = year - 1;
  if (view === 'history' && historyData) {
    for (const window of historyData.windows) {
      const start = window.samples[0]?.sampled_at;
      if (start != null) first = Math.min(first, new Date((start - (window.duration || 0)) * 1000).getFullYear());
    }
  }
  for (let y = Math.max(1970, first); y <= year + 1; y++) {
    const prior = holidayYears.get(y);
    if (prior?.retryAt > now) continue;
    const entry = {...prior, retryAt: Infinity};
    holidayYears.set(y, entry);
    api(`/api/holidays?country=${country}&year=${y}`).catch(() => ({stale: true})).then(result => {
      if (holidayYears.get(y) !== entry) return;
      entry.days = result.days ?? prior?.days ?? null;
      entry.stale = result.stale;
      entry.retryAt = nowSeconds() + (result.stale || !entry.days ? 3600 : 86400);
      applyHolidays();
    });
  }
}

function updateHolidayForm() {
  holidayCountry.hidden = !holidayToggle.checked;
  holidayCountry.textContent = regionName(draftCountry);
  $('makeup-setting').hidden = !holidayToggle.checked || draftCountry !== 'CN';
  let status = '';
  if (holidayToggle.checked && holidaySettings.enabled && draftCountry === holidaySettings.country) {
    const year = new Date(nowSeconds() * 1000).getFullYear();
    const entry = holidayYears.get(year);
    if (entry?.retryAt === Infinity) status = '正在更新节假日日历…';
    else if (!entry?.days) status = `${year} 年日历暂不可用，暂按每周排班计算。`;
    else if (entry.stale) status = '暂时无法更新，正在使用已缓存的日历。';
    else if (holidayYears.get(year + 1)?.days === null) status = `${year + 1} 年日历暂不可用，将自动重试。`;
  }
  $('holiday-status').textContent = status;
}

function resetHolidayForm() {
  draftCountry = holidaySettings.country;
  holidayToggle.checked = holidaySettings.enabled;
  makeup.checked = holidaySettings.makeup;
  updateHolidayForm();
}

function saveHolidayForm() {
  if (draftCountry !== holidaySettings.country || !holidayToggle.checked) holidayYears.clear();
  holidaySettings = {enabled: holidayToggle.checked, country: draftCountry, makeup: makeup.checked};
  try { localStorage.setItem(holidayKey, JSON.stringify(holidaySettings)); } catch (_) {}
  refreshHolidays();
  applyHolidays();
}

function renderCountries() {
  const query = holidaySearch.value.trim().toLowerCase();
  const matches = Object.keys(countries).filter(code =>
    [code, countries[code], regionName(code)].some(name => name.toLowerCase().includes(query)));
  const rank = code => code === draftCountry ? 0 : ['CN', 'US'].includes(code) ? 1 : 2;
  matches.sort((a, b) => rank(a) - rank(b) || regionName(a).localeCompare(regionName(b), 'zh-CN'));
  holidayList.innerHTML = matches.map(code =>
    `<button type="button" data-code="${code}" aria-pressed="${code === draftCountry}">${escapeHTML(regionName(code))}<span>${code}</span></button>`
  ).join('') || '<p class="muted">未找到匹配的地区</p>';
  holidayList.scrollTop = 0;
}

holidayToggle.addEventListener('change', updateHolidayForm);
holidayCountry.addEventListener('click', async () => {
  holidaySearch.value = '';
  renderCountries();
  holidayPicker.showModal();
  try {
    const result = await api('/api/holidays/countries');
    countries = {...result.countries, [draftCountry]: result.countries[draftCountry] || regionName(draftCountry)};
    renderCountries();
  } catch (_) { /* 离线时仍可切换本地已有的地区。 */ }
});
holidaySearch.addEventListener('input', renderCountries);
holidaySearch.addEventListener('keydown', event => {
  if (event.key === 'Escape' && !event.isComposing) {
    event.preventDefault();
    holidayPicker.close();
  }
  if (event.key === 'Enter' && !event.isComposing && holidayList.children.length === 1) holidayList.querySelector('button')?.click();
  if (event.key === 'ArrowDown') {
    event.preventDefault();
    holidayList.querySelector('button')?.focus();
  }
});
holidayList.addEventListener('click', event => {
  const code = event.target.closest('button')?.dataset.code;
  if (!code) return;
  draftCountry = code;
  updateHolidayForm();
  holidayPicker.close();
});
$('close-holiday-picker').addEventListener('click', () => holidayPicker.close());

function bindWorkingHours() {
  const grid = $('working-hours-grid');
  const dialog = $('working-hours-dialog');
  const hours = Array.from({length: 24}, (_, hour) => hour);
  const pad = hour => String(hour).padStart(2, '0');
  grid.innerHTML = `<thead><tr><td></td>${hours.map(hour => `<th scope="col">${pad(hour)}</th>`).join('')}</tr></thead>
    <tbody>${Q.weekdays.map((label, day) => `<tr><th scope="row">${label}</th>${hours.map(hour => {
      const name = `${label} ${pad(hour)}:00–${pad(hour + 1)}:00`;
      return `<td><button type="button" data-day="${day}" data-hour="${hour}" tabindex="-1"
        aria-label="${name}" title="${name}" aria-pressed="false"></button></td>`;
    }).join('')}</tr>`).join('')}</tbody>`;
  const buttons = Array.from(grid.querySelectorAll('button'));
  const buttonAt = (day, hour) => buttons[day * 24 + hour];
  const cell = button => ({day: Number(button.dataset.day), hour: Number(button.dataset.hour)});
  let draft = workingHours;
  let drag = null;
  let mouseHandled = false;

  function renderDraft(schedule) {
    draft = schedule;
    for (const button of buttons) {
      const {day, hour} = cell(button);
      button.setAttribute('aria-pressed', draft[day].includes(hour));
    }
    $('working-hours-count').textContent = `${draft.reduce((total, hours) => total + hours.length, 0)} 小时 / 周`;
  }

  function paint(original, anchor, target, selected) {
    renderDraft(original.map((hours, index) => {
      if (index < Math.min(anchor.day, target.day) || index > Math.max(anchor.day, target.day)) return hours;
      const next = new Set(hours);
      for (let hour = Math.min(anchor.hour, target.hour); hour <= Math.max(anchor.hour, target.hour); hour++) {
        if (selected) next.add(hour);
        else next.delete(hour);
      }
      return [...next].sort((a, b) => a - b);
    }));
  }

  grid.addEventListener('focusin', event => {
    const button = event.target.closest('button');
    if (!button) return;
    grid.querySelector('[tabindex="0"]')?.setAttribute('tabindex', '-1');
    button.tabIndex = 0;
  });
  grid.addEventListener('keydown', event => {
    const offsets = {ArrowUp: [-1, 0], ArrowDown: [1, 0], ArrowLeft: [0, -1], ArrowRight: [0, 1]};
    const button = event.target.closest('button');
    const offset = offsets[event.key];
    if (!button || !offset) return;
    event.preventDefault();
    const {day, hour} = cell(button);
    const [row, column] = offset;
    buttonAt(Math.max(0, Math.min(6, day + row)), Math.max(0, Math.min(23, hour + column))).focus();
  });
  grid.addEventListener('click', event => {
    const button = event.target.closest('button');
    if (!button || (event.detail > 0 && mouseHandled)) return;
    const anchor = cell(button);
    paint(draft, anchor, anchor, !draft[anchor.day].includes(anchor.hour));
  });
  grid.addEventListener('pointerdown', event => {
    const button = event.target.closest('button');
    mouseHandled = false;
    if (!button || event.pointerType !== 'mouse' || event.button !== 0) return;
    mouseHandled = true;
    event.preventDefault();
    button.focus({preventScroll: true});
    const anchor = cell(button);
    drag = {id: event.pointerId, original: draft, anchor, target: anchor,
      selected: !draft[anchor.day].includes(anchor.hour)};
    grid.setPointerCapture(event.pointerId);
    paint(drag.original, anchor, anchor, drag.selected);
  });
  grid.addEventListener('pointermove', event => {
    if (drag?.id !== event.pointerId) return;
    const hit = document.elementFromPoint(event.clientX, event.clientY)?.closest('button[data-hour]');
    if (!hit || !grid.contains(hit)) return;
    const target = cell(hit);
    if (target.day === drag.target.day && target.hour === drag.target.hour) return;
    drag.target = target;
    paint(drag.original, drag.anchor, target, drag.selected);
  });
  grid.addEventListener('pointerup', event => {
    if (drag?.id === event.pointerId) drag = null;
  });
  grid.addEventListener('lostpointercapture', event => {
    if (drag?.id !== event.pointerId) return;
    renderDraft(drag.original);
    drag = null;
  });

  $('working-hours-button').addEventListener('click', () => {
    renderDraft(workingHours);
    resetHolidayForm();
    dialog.showModal();
  });
  $('working-hours-zone').textContent = Intl.DateTimeFormat().resolvedOptions().timeZone;
  $('working-hours-default').addEventListener('click', () => renderDraft(Q.defaultWorkingHours));
  $('working-hours-clear').addEventListener('click', () => renderDraft(Q.normalizeWorkingHours([])));
  $('working-hours-form').addEventListener('submit', event => {
    event.preventDefault();
    if (event.submitter?.value === 'save') {
      workingHours = draft;
      try { localStorage.setItem(workingHoursKey, JSON.stringify(workingHours)); } catch (_) {}
      saveHolidayForm();
    }
    dialog.close();
  });
  buttonAt(0, 9).tabIndex = 0;
}
bindWorkingHours();
$('account-grid').addEventListener('click', async event => {
  const login = event.target.closest('.reauthorize');
  if (login) {
    const account = currentState.accounts.find(row => row.key === login.dataset.key);
    return startLogin(account.provider, account);
  }
  const stop = event.target.closest('.stop-sampling');
  if (event.target.closest('#empty-add')) return openAccounts();
  if (!stop) return;
  stop.disabled = true;
  try { await api('/api/accounts', {key: stop.dataset.key, enabled: false}); await update(); }
  catch (error) { notice(error.message); stop.disabled = false; }
});
$('nav-overview').addEventListener('click', () => setView('overview'));
$('nav-history').addEventListener('click', () => setView('history'));
$('ranges').addEventListener('click', event => {
  const button = event.target.closest('[data-range]');
  if (!button) return;
  range = button.dataset.range;
  historyHover = null;
  for (const item of $('ranges').children) item.setAttribute('aria-pressed', String(item === button));
  loadHistory().catch(error => notice(error.message));
});
$('refresh').addEventListener('click', async () => {
  $('refresh').disabled = true;
  try { await api('/api/refresh', {}); await update(); }
  catch (error) { notice(error.message); }
  finally { $('refresh').disabled = false; }
});
$('disconnect').addEventListener('click', async () => {
  try { await api('/api/logout', {}); showLogin(); }
  catch (error) { notice(error.message); }
});
update();
setInterval(() => { if (authenticated && !document.hidden && !stateRequest) update(); }, 10000);
document.addEventListener('visibilitychange', () => { if (authenticated && !document.hidden) update(); });
setInterval(() => {
  if (authenticated && !document.hidden) document.querySelectorAll('[data-reset-at]').forEach(element => {
    element.textContent = Q.resetLabel(Number(element.dataset.resetAt), nowSeconds());
  });
}, 1000);
