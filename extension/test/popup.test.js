const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const POPUP_JS_PATH = path.resolve(__dirname, '../popup.js');
const POPUP_HTML_PATH = path.resolve(__dirname, '../popup.html');
const BACKGROUND_JS_PATH = path.resolve(__dirname, '../background.js');
const CONTENT_JS_PATH = path.resolve(__dirname, '../content.js');

const popupSource = fs.readFileSync(POPUP_JS_PATH, 'utf8');
const popupHtml = fs.readFileSync(POPUP_HTML_PATH, 'utf8');
const backgroundSource = fs.readFileSync(BACKGROUND_JS_PATH, 'utf8');
const contentSource = fs.readFileSync(CONTENT_JS_PATH, 'utf8');

const popupExports = require(POPUP_JS_PATH);

function makeFakeElement(id = '', tag = 'div') {
  const classes = new Set();
  const listeners = new Map();
  const children = [];
  const el = {
    id,
    tagName: tag.toUpperCase(),
    value: '',
    innerText: '',
    textContent: '',
    title: '',
    disabled: false,
    checked: true,
    dataset: {},
    style: {},
    children,
    onclick: null,
    classList: {
      add(...cls) {
        cls.forEach((c) => classes.add(c));
      },
      remove(...cls) {
        cls.forEach((c) => classes.delete(c));
      },
      contains(c) {
        return classes.has(c);
      },
    },
    get className() {
      return Array.from(classes).join(' ');
    },
    set className(val) {
      classes.clear();
      String(val || '')
        .split(/\s+/)
        .filter(Boolean)
        .forEach((c) => classes.add(c));
    },
    set innerHTML(val) {
      this._innerHTML = val;
      if (val === '') children.length = 0;
    },
    get innerHTML() {
      return this._innerHTML || '';
    },
    appendChild(child) {
      children.push(child);
      return child;
    },
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    async dispatchEvent(evt) {
      const fns = listeners.get(evt.type) || [];
      for (const fn of fns) {
        await fn(evt);
      }
    },
    click() {
      return this.dispatchEvent({ type: 'click', preventDefault() {}, stopPropagation() {} });
    },
    focus() {
      this._focused = true;
    },
    querySelector(sel) {
      if (sel === '.totp-seconds-label') return makeFakeElement('', 'span');
      if (sel === '.totp-progress-bar-fill') return makeFakeElement('', 'div');
      return null;
    },
    querySelectorAll() {
      return [];
    },
  };
  return el;
}

function loadPopupHarness({
  tabUrl = 'https://github.com/login',
  runtimeHandler = null,
  tabSendMessageResult = { success: true },
} = {}) {
  const ids = [
    'statusBadge',
    'popupBanner',
    'popupBannerText',
    'popupBannerClose',
    'viewOffline',
    'retryConnectionBtn',
    'viewUnpaired',
    'viewLocked',
    'viewVault',
    'viewGenerator',
    'footerVersion',
    'tabBtnVault',
    'tabBtnGenerator',
    'currentDomain',
    'searchInput',
    'clearSearchBtn',
    'credentialsList',
    'noMatchesState',
    'goToGeneratorBtn',
    'pairingCodeInput',
    'pairBtn',
    'refreshLockBtn',
    'generatedSecretText',
    'regenSecretBtn',
    'copySecretBtn',
    'saveSecretBtn',
    'fillSecretBtn',
    'entSeg1',
    'entSeg2',
    'entSeg3',
    'entSeg4',
    'entropyScoreLabel',
    'entropyCrackLabel',
    'modeBtnPassword',
    'modeBtnPassphrase',
    'passwordControls',
    'passphraseControls',
    'lengthSlider',
    'lengthValueDisplay',
    'chkUpper',
    'chkLower',
    'chkNumbers',
    'chkSymbols',
    'chkAmbiguous',
    'wordCountSlider',
    'wordCountValueDisplay',
    'separatorSelect',
    'chkCapitalize',
    'chkAddNumber',
  ];

  const elements = new Map();
  for (const id of ids) {
    const el = makeFakeElement(id);
    if (id === 'lengthSlider') el.value = '20';
    if (id === 'wordCountSlider') el.value = '5';
    if (id === 'separatorSelect') el.value = '-';
    if (id === 'chkAmbiguous') el.checked = false;
    elements.set(id, el);
  }

  const docListeners = new Map();
  const intervals = [];
  const clearedIntervals = [];
  let windowClosed = false;
  const runtimeMessages = [];
  const tabMessages = [];

  const documentMock = {
    getElementById(id) {
      return elements.get(id) || null;
    },
    createElement(tag) {
      return makeFakeElement('', tag);
    },
    querySelectorAll(sel) {
      if (sel === '[data-totp-box="true"]') return [];
      return [];
    },
    addEventListener(type, fn) {
      if (!docListeners.has(type)) docListeners.set(type, []);
      docListeners.get(type).push(fn);
    },
    async dispatchEvent(evt) {
      const fns = docListeners.get(evt.type) || [];
      for (const fn of fns) {
        await fn(evt);
      }
    },
  };

  const chromeMock = {
    tabs: {
      async query() {
        return tabUrl === null ? [] : [{ id: 101, url: tabUrl }];
      },
      async sendMessage(tabId, msg) {
        tabMessages.push({ tabId, msg });
        return typeof tabSendMessageResult === 'function'
          ? tabSendMessageResult(tabId, msg)
          : tabSendMessageResult;
      },
    },
    runtime: {
      lastError: null,
      getManifest() {
        return { version: '1.4.1' };
      },
      sendMessage(msg, cb) {
        runtimeMessages.push(msg);
        if (runtimeHandler) {
          runtimeHandler(msg, cb, chromeMock.runtime);
        } else if (cb) {
          cb({ success: true, status: 'unlocked', paired: true, version: '1.4.1' });
        }
      },
    },
    storage: {
      local: {
        async get() {
          return {};
        },
        set() {},
      },
    },
  };

  let nextIntervalId = 1;
  const context = {
    document: documentMock,
    window: {
      close() {
        windowClosed = true;
      },
    },
    navigator: {
      clipboard: {
        async writeText() {},
      },
    },
    chrome: chromeMock,
    crypto: {
      getRandomValues(arr) {
        for (let i = 0; i < arr.length; i++) arr[i] = (i * 1234567 + 42) >>> 0;
        return arr;
      },
    },
    URL,
    setTimeout(fn, ms) {
      const t = setTimeout(fn, ms);
      if (t && typeof t.unref === 'function') t.unref();
      return t;
    },
    clearTimeout,
    setInterval(fn, ms) {
      const id = nextIntervalId++;
      intervals.push({ id, fn, ms });
      return id;
    },
    clearInterval(id) {
      clearedIntervals.push(id);
    },
    module: { exports: {} },
    exports: {},
  };

  vm.runInNewContext(popupSource, context, { filename: POPUP_JS_PATH });

  return {
    elements,
    documentMock,
    runtimeMessages,
    tabMessages,
    intervals,
    clearedIntervals,
    wasWindowClosed: () => windowClosed,
    async init() {
      await documentMock.dispatchEvent({ type: 'DOMContentLoaded' });
    },
  };
}

test('Static contract: zero alert() calls in extension JS and required UI nodes present in popup.html', () => {
  assert.equal(/\balert\s*\(/.test(popupSource), false, 'popup.js must not call alert()');
  assert.equal(/\balert\s*\(/.test(backgroundSource), false, 'background.js must not call alert()');
  assert.equal(/\balert\s*\(/.test(contentSource), false, 'content.js must not call alert()');

  assert.ok(popupHtml.includes('id="popupBanner"'));
  assert.ok(popupHtml.includes('id="viewOffline"'));
  assert.ok(popupHtml.includes('id="saveSecretBtn"'));
});

test('Pure generator & state helpers satisfy security and edge-case contracts', () => {
  assert.throws(() => popupExports.getSecureRandomInt(10, {}), /Secure RNG unavailable/);

  // Rejection sampling: max = 3, range = 2^32 (4294967296), limit = 4294967295.
  // First value 4294967295 must be rejected; second value 4 must yield 4 % 3 === 1.
  let idx = 0;
  const values = [4294967295, 4];
  const mockRng = {
    getRandomValues(arr) {
      arr[0] = values[idx++];
      return arr;
    },
  };
  assert.equal(popupExports.getSecureRandomInt(3, mockRng), 1);
  assert.equal(idx, 2);

  assert.equal(popupExports.generatePasswordString(12, '', []), '');
  const pwd = popupExports.generatePasswordString(16, 'abcDEF123!@#', ['abc', 'DEF', '123', '!@#'], {
    getRandomValues(arr) {
      arr[0] = 7;
      return arr;
    },
  });
  assert.equal(pwd.length, 16);

  assert.equal(popupExports.determineBridgeState(null), 'offline');
  assert.equal(popupExports.determineBridgeState({ success: false }), 'offline');
  assert.equal(popupExports.determineBridgeState({ success: true, paired: false }), 'unpaired');
  assert.equal(popupExports.determineBridgeState({ success: true, paired: true, status: 'locked' }), 'locked');
  assert.equal(popupExports.determineBridgeState({ success: true, paired: true, status: 'unlocked' }), 'unlocked');

  assert.deepEqual(popupExports.shouldRolloverTotpStep(100, 3000), { rolled: false, currentStep: 100 });
  assert.deepEqual(popupExports.shouldRolloverTotpStep(100, 3030), { rolled: true, currentStep: 101 });
  assert.equal(popupExports.hasVersionMismatch('1.5.0', '1.4.1'), true);
  assert.equal(popupExports.hasVersionMismatch('1.4.2', '1.4.1'), false);
  assert.equal(popupExports.isHttpTabUrl('https://example.com'), true);
  assert.equal(popupExports.isHttpTabUrl('chrome://settings'), false);
});

test('Popup validates 6-digit PIN client-side and shows inline banner without PAIR call', async () => {
  const h = loadPopupHarness({
    runtimeHandler(msg, cb) {
      if (msg.action === 'CHECK_STATUS') {
        cb({ success: true, paired: false, status: 'unlocked', version: '1.4.1' });
      } else if (msg.action === 'TRY_AUTO_PAIR') {
        cb({ success: false });
      } else if (msg.action === 'PAIR') {
        cb({ success: true, token: 'paired-token' });
      }
    },
  });

  await h.init();
  const pinInput = h.elements.get('pairingCodeInput');
  const pairBtn = h.elements.get('pairBtn');
  const banner = h.elements.get('popupBanner');
  const bannerText = h.elements.get('popupBannerText');

  pinInput.value = '12ab';
  await pairBtn.click();
  assert.equal(h.runtimeMessages.some((m) => m.action === 'PAIR'), false);
  assert.equal(banner.classList.contains('hidden'), false);
  assert.match(bannerText.innerText, /6-digit/);

  pinInput.value = '654321';
  await pairBtn.click();
  const pairMsg = h.runtimeMessages.find((m) => m.action === 'PAIR');
  assert.ok(pairMsg);
  assert.equal(pairMsg.code, '654321');
});

test('Popup handles non-HTTP tab cleanly and guards saveSecretBtn URL', async () => {
  const h = loadPopupHarness({
    tabUrl: 'chrome://settings',
    runtimeHandler(msg, cb) {
      if (msg.action === 'CHECK_STATUS') {
        cb({ success: true, paired: true, status: 'unlocked', version: '1.4.1' });
      } else if (msg.action === 'CAPTURE_CREDENTIAL') {
        cb({ success: true });
      }
    },
  });

  await h.init();
  assert.equal(
    h.elements.get('noMatchesState').classList.contains('hidden'),
    false,
    'Non-HTTP tab must show #noMatchesState rather than blank panel'
  );
  assert.equal(
    h.runtimeMessages.some((m) => m.action === 'QUERY_CREDENTIALS'),
    false
  );

  await h.elements.get('tabBtnGenerator').click();
  await h.elements.get('saveSecretBtn').click();
  const capMsg = h.runtimeMessages.find((m) => m.action === 'CAPTURE_CREDENTIAL');
  assert.ok(capMsg);
  assert.equal(capMsg.url, '');
});

test('Popup preserves active search filter across TOTP refresh and stops ticker when leaving vault', async () => {
  const h = loadPopupHarness({
    tabUrl: 'https://example.com/login',
    runtimeHandler(msg, cb) {
      if (msg.action === 'CHECK_STATUS') {
        cb({ success: true, paired: true, status: 'unlocked', version: '1.4.1' });
      } else if (msg.action === 'QUERY_CREDENTIALS') {
        cb({
          success: true,
          matches: [
            { id: '1', title: 'Alpha Account', username: 'alice', password: 'Password123!' },
            { id: '2', title: 'Beta Account', username: 'bob', password: 'Password456!' },
          ],
        });
      }
    },
  });

  await h.init();
  assert.equal(h.elements.get('credentialsList').children.length, 2);

  const searchInput = h.elements.get('searchInput');
  searchInput.value = 'beta';
  await searchInput.dispatchEvent({ type: 'input', target: searchInput });
  assert.equal(h.elements.get('credentialsList').children.length, 1);

  // Trigger a refresh via clicking Vault tab (which calls checkState -> loadCredentials)
  await h.elements.get('tabBtnVault').click();
  assert.equal(
    h.elements.get('credentialsList').children.length,
    1,
    'Search filter must persist across credential reloads'
  );

  // Switch to Generator tab -> ticker interval must be cleared
  await h.elements.get('tabBtnGenerator').click();
  assert.ok(h.clearedIntervals.length > 0, 'stopTotpTicker must clear active interval');
});

test('Popup shows inline banner instead of closing when content script returns success:false', async () => {
  const h = loadPopupHarness({
    tabUrl: 'https://example.com',
    tabSendMessageResult: { success: false, error: 'No suitable input field found to fill password' },
    runtimeHandler(msg, cb) {
      if (msg.action === 'CHECK_STATUS') {
        cb({ success: true, paired: true, status: 'unlocked', version: '1.4.1' });
      } else if (msg.action === 'QUERY_CREDENTIALS') {
        cb({
          success: true,
          matches: [{ id: '1', title: 'Site', username: 'u', password: 'p' }],
        });
      }
    },
  });

  await h.init();
  await h.elements.get('tabBtnGenerator').click();
  await h.elements.get('fillSecretBtn').click();

  assert.equal(h.wasWindowClosed(), false, 'Popup must stay open when fill fails');
  assert.equal(h.elements.get('popupBanner').classList.contains('hidden'), false);
  assert.match(h.elements.get('popupBannerText').innerText, /No suitable input field/);
});
