const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const BACKGROUND_JS_PATH = path.resolve(__dirname, '../background.js');
const backgroundSource = fs.readFileSync(BACKGROUND_JS_PATH, 'utf8');

function createStorageArea(initial = {}) {
  const store = { ...initial };
  return {
    _store: store,
    async get(keys) {
      if (Array.isArray(keys)) {
        const out = {};
        for (const k of keys) {
          if (Object.prototype.hasOwnProperty.call(store, k)) out[k] = store[k];
        }
        return out;
      }
      return { ...store };
    },
    async set(obj) {
      Object.assign(store, obj);
    },
    async remove(keys) {
      const list = Array.isArray(keys) ? keys : [keys];
      for (const k of list) delete store[k];
    },
  };
}

function loadBackground({
  sessionInitial = {},
  localInitial = {},
  tabsQueryResult = [],
  fetchImpl = null,
  setTimeoutImpl = null,
} = {}) {
  const badgeTexts = [];
  const badgeColors = [];
  const listeners = {
    onMessage: [],
    onActivated: [],
    onUpdated: [],
    onInstalled: [],
    onStartup: [],
  };

  const sessionStorage = createStorageArea(sessionInitial);
  const localStorage = createStorageArea(localInitial);

  const chromeMock = {
    storage: {
      session: sessionStorage,
      local: localStorage,
    },
    action: {
      async setBadgeText(arg) {
        badgeTexts.push(arg.text);
      },
      async setBadgeBackgroundColor(arg) {
        badgeColors.push(arg.color);
      },
    },
    tabs: {
      async query() {
        return tabsQueryResult;
      },
      onActivated: {
        addListener(fn) {
          listeners.onActivated.push(fn);
        },
      },
      onUpdated: {
        addListener(fn) {
          listeners.onUpdated.push(fn);
        },
      },
    },
    runtime: {
      onMessage: {
        addListener(fn) {
          listeners.onMessage.push(fn);
        },
      },
      onInstalled: {
        addListener(fn) {
          listeners.onInstalled.push(fn);
        },
      },
      onStartup: {
        addListener(fn) {
          listeners.onStartup.push(fn);
        },
      },
    },
  };

  const moduleObj = { exports: {} };
  const context = {
    chrome: chromeMock,
    fetch: fetchImpl || (async () => { throw new Error('fetch not mocked'); }),
    AbortController,
    URL,
    setTimeout: setTimeoutImpl || setTimeout,
    clearTimeout,
    console,
    module: moduleObj,
    exports: moduleObj.exports,
  };

  vm.runInNewContext(backgroundSource, context, { filename: BACKGROUND_JS_PATH });

  return {
    bg: context.module.exports,
    chromeMock,
    sessionStorage,
    localStorage,
    badgeTexts,
    badgeColors,
    listeners,
  };
}

function makeResponse(status, bodyObj = {}) {
  return {
    ok: status >= 200 && status < 300,
    status,
    async json() {
      return bodyObj;
    },
  };
}

test('getStoredConfig prefers session token while still reading bridgeUrl from local storage', async () => {
  const { bg } = loadBackground({
    sessionInitial: { pairingToken: 'sess-tok' },
    localInitial: { pairingToken: 'local-tok', bridgeUrl: 'http://127.0.0.1:49999' },
  });

  const cfg = await bg.getStoredConfig();
  assert.equal(cfg.pairingToken, 'sess-tok');
  assert.equal(cfg.bridgeUrl, 'http://127.0.0.1:49999');
});

test('setStoredToken stores token in session storage only (never plaintext local storage) and clearStoredToken purges both', async () => {
  const { bg, sessionStorage, localStorage } = loadBackground({
    localInitial: { pairingToken: 'legacy-plaintext-tok' },
  });
  await bg.setStoredToken('tok-123');
  assert.equal(sessionStorage._store.pairingToken, 'tok-123');
  assert.equal(localStorage._store.pairingToken, undefined);

  await bg.clearStoredToken();
  assert.equal(sessionStorage._store.pairingToken, undefined);
  assert.equal(localStorage._store.pairingToken, undefined);
});

test('getStoredConfig rejects non-loopback bridgeUrl and falls back to DEFAULT_BRIDGE_URL', async () => {
  const { bg } = loadBackground({
    sessionInitial: { pairingToken: 'sess-tok' },
    localInitial: { bridgeUrl: 'https://evil.example.com:48292' },
  });
  const cfg = await bg.getStoredConfig();
  assert.equal(cfg.bridgeUrl, bg.DEFAULT_BRIDGE_URL);
  assert.equal(bg.isValidBridgeUrl('http://127.0.0.1:48292'), true);
  assert.equal(bg.isValidBridgeUrl('http://localhost:49999'), true);
  assert.equal(bg.isValidBridgeUrl('https://attacker.com:48292'), false);
  assert.equal(bg.isValidBridgeUrl('http://127.0.0.1:80'), false);
  assert.equal(bg.isValidBridgeUrl('http://user:pass@127.0.0.1:48292'), false);
});

test('fetchBridgeStatus uses /api/v1/status and only falls back to /status on 404 or network error', async () => {
  const calls500 = [];
  const env500 = loadBackground({
    localInitial: { pairingToken: 'tok-1' },
    fetchImpl: async (url) => {
      calls500.push(url);
      return makeResponse(500, { error: 'boom' });
    },
  });
  const res500 = await env500.bg.fetchBridgeStatus();
  assert.equal(res500.success, false);
  assert.equal(calls500.length, 1, 'HTTP 500 must NOT retry legacy /status');

  const calls404 = [];
  const env404 = loadBackground({
    localInitial: { pairingToken: 'tok-1' },
    fetchImpl: async (url) => {
      calls404.push(url);
      if (url.endsWith('/api/v1/status')) return makeResponse(404);
      return makeResponse(200, { status: 'unlocked', version: '1.4.1', autoPairArmed: false });
    },
  });
  const res404 = await env404.bg.fetchBridgeStatus();
  assert.equal(res404.success, true);
  assert.equal(res404.status, 'unlocked');
  assert.deepEqual(calls404, [
    'http://127.0.0.1:48292/api/v1/status',
    'http://127.0.0.1:48292/status',
  ]);
});

test('fetchBridgeStatus aborts and reports offline when fetch stalls past timeout', async () => {
  let fetchCalls = 0;
  let aborted = false;
  const { bg } = loadBackground({
    setTimeoutImpl: (fn, ms, ...args) => setTimeout(fn, ms >= 1000 ? 15 : ms, ...args),
    fetchImpl: (_url, opts) => {
      fetchCalls++;
      return new Promise((_resolve, reject) => {
        opts.signal.addEventListener('abort', () => {
          aborted = true;
          const err = new Error('Aborted');
          err.name = 'AbortError';
          reject(err);
        });
      });
    },
  });

  const res = await bg.fetchBridgeStatus();
  assert.equal(aborted, true, 'stalled fetch must be aborted by timeout');
  assert.equal(fetchCalls, 1, 'AbortError must not retry legacy /status');
  assert.equal(res.success, false);
  assert.equal(res.bridgeReachable, false);
  assert.equal(res.error, 'Bridge offline or unreachable');
});

test('fetchBridgeStatus passes AbortSignal to fetch and clears timer on completion', async () => {
  let receivedSignal = null;
  const { bg } = loadBackground({
    fetchImpl: async (_url, opts) => {
      receivedSignal = opts.signal;
      return makeResponse(200, { status: 'locked', version: '1.4.1' });
    },
  });

  const res = await bg.fetchBridgeStatus();
  assert.equal(res.success, true);
  assert.equal(res.status, 'locked');
  assert.ok(receivedSignal, 'fetch must receive AbortController signal');
  assert.equal(receivedSignal.aborted, false);
});

test('isValidInstallTabUrl strictly accepts loopback install URLs only', () => {
  const { bg } = loadBackground();
  assert.equal(bg.isValidInstallTabUrl('http://127.0.0.1:48292/api/v1/extension/install'), true);
  assert.equal(bg.isValidInstallTabUrl('http://127.0.0.1:48292/extension/install'), true);
  assert.equal(bg.isValidInstallTabUrl('https://127.0.0.1:48292/api/v1/extension/install'), false);
  assert.equal(bg.isValidInstallTabUrl('http://localhost:48292/api/v1/extension/install'), false);
  assert.equal(bg.isValidInstallTabUrl('http://127.0.0.1:9999/api/v1/extension/install'), false);
  assert.equal(bg.isValidInstallTabUrl('https://evil.com/extension/install'), false);
  assert.equal(bg.isValidInstallTabUrl(''), false);
});

test('tryAutoPairFromInstallTabs deduplicates concurrent calls against single-use /pair/auto', async () => {
  let autoPairCalls = 0;
  const { bg, sessionStorage, localStorage } = loadBackground({
    tabsQueryResult: [{ url: 'http://127.0.0.1:48292/api/v1/extension/install' }],
    fetchImpl: async (url) => {
      if (url.endsWith('/status')) {
        return makeResponse(200, {
          status: 'unlocked',
          version: '1.4.1',
          autoPairArmed: true,
        });
      }
      if (url.endsWith('/pair/auto')) {
        autoPairCalls++;
        await new Promise((r) => setTimeout(r, 15));
        if (autoPairCalls > 1) {
          return makeResponse(401, { error: 'Auto-pairing window is not active' });
        }
        return makeResponse(200, { token: 'auto-paired-token' });
      }
      return makeResponse(404);
    },
  });

  const [r1, r2, r3] = await Promise.all([
    bg.tryAutoPairFromInstallTabs(),
    bg.tryAutoPairFromInstallTabs(),
    bg.tryAutoPairFromInstallTabs(),
  ]);

  assert.equal(autoPairCalls, 1, 'Concurrent auto-pair triggers must invoke /pair/auto only once');
  assert.equal(r1.success, true);
  assert.equal(r2.success, true);
  assert.equal(r3.success, true);
  assert.equal(sessionStorage._store.pairingToken, 'auto-paired-token');
  assert.equal(localStorage._store.pairingToken, undefined);
});

test('queryCredentials and captureCredential clear token on 401 and report locked on 423', async () => {
  const env423 = loadBackground({
    sessionInitial: { pairingToken: 'tok-valid' },
    fetchImpl: async () => makeResponse(423, { error: 'Vault is locked' }),
  });
  const qLocked = await env423.bg.queryCredentials('https://example.com');
  assert.equal(qLocked.success, false);
  assert.equal(qLocked.locked, true);
  assert.equal(env423.badgeTexts.at(-1), '🔒');

  const env401 = loadBackground({
    sessionInitial: { pairingToken: 'tok-expired' },
    localInitial: { pairingToken: 'tok-expired' },
    fetchImpl: async () => makeResponse(401, { error: 'Unauthorized' }),
  });
  const cUnauth = await env401.bg.captureCredential('https://example.com', 'u', 'p');
  assert.equal(cUnauth.success, false);
  assert.equal(cUnauth.unauthorized, true);
  assert.equal(env401.sessionStorage._store.pairingToken, undefined);
  assert.equal(env401.localStorage._store.pairingToken, undefined);
  assert.equal(env401.badgeTexts.at(-1), '?');
});

test('handleRuntimeMessage blocks PAIR/TRY_AUTO_PAIR/GET_CONFIG from content scripts and enforces sender.tab.url', async () => {
  let queriedUrl = null;
  const { bg } = loadBackground({
    sessionInitial: { pairingToken: 'secret-token' },
    fetchImpl: async (url, opts) => {
      if (url.endsWith('/query')) {
        queriedUrl = JSON.parse(opts.body).url;
        return makeResponse(200, { matches: [] });
      }
      return makeResponse(200, { status: 'unlocked' });
    },
  });

  const sendMsg = (msg, sender) =>
    new Promise((resolve) => {
      bg.handleRuntimeMessage(msg, sender, resolve);
    });

  const pairFromTab = await sendMsg(
    { action: 'PAIR', code: '123456' },
    { tab: { url: 'https://evil.example' } }
  );
  assert.equal(pairFromTab.success, false);
  assert.match(pairFromTab.error, /Unauthorized/i);

  const autoPairFromTab = await sendMsg(
    { action: 'TRY_AUTO_PAIR' },
    { tab: { url: 'https://evil.example' } }
  );
  assert.equal(autoPairFromTab.success, false);
  assert.match(autoPairFromTab.error, /Unauthorized/i);

  const cfgFromTab = await sendMsg(
    { action: 'GET_CONFIG' },
    { tab: { url: 'https://evil.example' } }
  );
  assert.equal(cfgFromTab.pairingToken, undefined);
  assert.match(cfgFromTab.error, /Unauthorized/i);

  await sendMsg(
    { action: 'QUERY_CREDENTIALS', url: 'https://bank.com' },
    { tab: { url: 'https://evil.example/login' } }
  );
  assert.equal(
    queriedUrl,
    'https://evil.example/login',
    'sender.tab.url must override spoofed message.url'
  );
});

test('handleRuntimeMessage rejects QUERY_CREDENTIALS and CAPTURE_CREDENTIAL when sender.tab lacks url without falling back to message.url', async () => {
  let fetchCalls = 0;
  const capturedBodies = [];
  const { bg } = loadBackground({
    sessionInitial: { pairingToken: 'secret-token' },
    fetchImpl: async (url, opts) => {
      fetchCalls++;
      capturedBodies.push({ url, body: opts && opts.body ? JSON.parse(opts.body) : null });
      return makeResponse(200, { matches: [] });
    },
  });

  const sendMsgSync = (msg, sender) => {
    let response;
    const ret = bg.handleRuntimeMessage(msg, sender, (res) => {
      response = res;
    });
    return { ret, response };
  };

  const qMissingUrl = sendMsgSync(
    { action: 'QUERY_CREDENTIALS', url: 'https://bank.com' },
    { tab: { id: 3 } }
  );
  assert.equal(qMissingUrl.ret, false);
  assert.equal(qMissingUrl.response.success, false);
  assert.match(qMissingUrl.response.error, /Unauthorized/i);

  const cMissingUrl = sendMsgSync(
    {
      action: 'CAPTURE_CREDENTIAL',
      url: 'https://bank.com',
      username: 'alice',
      password: 'secret',
    },
    { tab: { id: 3 } }
  );
  assert.equal(cMissingUrl.ret, false);
  assert.equal(cMissingUrl.response.success, false);
  assert.match(cMissingUrl.response.error, /Unauthorized/i);

  const qEmptyUrl = sendMsgSync(
    { action: 'QUERY_CREDENTIALS', url: 'https://bank.com' },
    { tab: { id: 3, url: '' } }
  );
  assert.equal(qEmptyUrl.ret, false);
  assert.equal(qEmptyUrl.response.success, false);
  assert.match(qEmptyUrl.response.error, /Unauthorized/i);

  assert.equal(fetchCalls, 0, 'Missing sender.tab.url must perform zero fetch calls');

  // Extension popup context (no sender.tab) continues to use message.url
  const popupQuery = await new Promise((resolve) => {
    bg.handleRuntimeMessage({ action: 'QUERY_CREDENTIALS', url: 'https://popup.example' }, {}, resolve);
  });
  assert.equal(popupQuery.success, true);
  assert.equal(fetchCalls, 1);
  assert.equal(capturedBodies[0].body.url, 'https://popup.example');
});
