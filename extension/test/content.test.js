const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const CONTENT_JS_PATH = path.resolve(__dirname, '../content.js');
const contentSource = fs.readFileSync(CONTENT_JS_PATH, 'utf8');

function createMockDom({
  matches = [{ id: '1', title: 'App', username: 'alice', password: 'pw', totp: '987654' }],
} = {}) {
  class MockElement {
    constructor(tagName, attrs = {}) {
      this.tagName = tagName.toUpperCase();
      this.nodeType = 1;
      this.attributes = { ...attrs };
      this.dataset = {};
      this.style = {};
      this.children = [];
      this.parentNode = null;
      this.parentElement = null;
      this.isConnected = true;
      this.shadowRoot = null;
      this._closedShadow = null;
      this._value = attrs.value || '';
      this._listeners = new Map();
      this._classList = new Set(
        String(attrs.class || '')
          .split(/\s+/)
          .filter(Boolean)
      );
      this._rect = { top: 40, left: 40, right: 240, bottom: 80, width: 200, height: 40 };
    }
    get id() {
      return this.attributes.id || '';
    }
    set id(v) {
      this.attributes.id = v;
    }
    get name() {
      return this.attributes.name || '';
    }
    get type() {
      return this.attributes.type || (this.tagName === 'INPUT' ? 'text' : '');
    }
    get disabled() {
      return Boolean(this.attributes.disabled);
    }
    get readOnly() {
      return Boolean(this.attributes.readonly);
    }
    get maxLength() {
      return this.attributes.maxlength !== undefined ? Number(this.attributes.maxlength) : -1;
    }
    get value() {
      return this._value;
    }
    set value(v) {
      this._value = String(v);
    }
    get className() {
      return Array.from(this._classList).join(' ');
    }
    set className(v) {
      this._classList = new Set(String(v || '').split(/\s+/).filter(Boolean));
    }
    get classList() {
      const self = this;
      return {
        contains(c) {
          return self._classList.has(c);
        },
        add(c) {
          self._classList.add(c);
        },
      };
    }
    getAttribute(k) {
      return Object.prototype.hasOwnProperty.call(this.attributes, k)
        ? String(this.attributes[k])
        : null;
    }
    hasAttribute(k) {
      return Object.prototype.hasOwnProperty.call(this.attributes, k);
    }
    appendChild(child) {
      child.parentNode = this;
      child.parentElement = this;
      child.isConnected = this.isConnected;
      this.children.push(child);
      return child;
    }
    removeChild(child) {
      const idx = this.children.indexOf(child);
      if (idx >= 0) this.children.splice(idx, 1);
      child.parentNode = null;
      child.parentElement = null;
      return child;
    }
    attachShadow({ mode }) {
      const root = new MockElement('#shadow-root');
      root.host = this;
      if (mode === 'open') this.shadowRoot = root;
      this._closedShadow = root;
      return root;
    }
    getRootNode() {
      let cur = this;
      while (cur.parentNode) cur = cur.parentNode;
      return cur;
    }
    get form() {
      let cur = this.parentNode;
      while (cur) {
        if (cur.tagName === 'FORM') return cur;
        cur = cur.parentNode;
      }
      return null;
    }
    closest(sel) {
      if (sel === 'form') return this.form;
      return null;
    }
    contains(target) {
      if (this === target) return true;
      for (const c of this.children) {
        if (c.contains(target)) return true;
      }
      return false;
    }
    getBoundingClientRect() {
      return this._rect;
    }
    focus() {}
    addEventListener(type, fn) {
      if (!this._listeners.has(type)) this._listeners.set(type, []);
      this._listeners.get(type).push(fn);
    }
    removeEventListener(type, fn) {
      const list = this._listeners.get(type);
      if (!list) return;
      const idx = list.indexOf(fn);
      if (idx >= 0) list.splice(idx, 1);
    }
    dispatchEvent(evt) {
      const list = this._listeners.get(evt.type) || [];
      for (const fn of list) fn(evt);
      return true;
    }
    querySelectorAll(sel) {
      const results = [];
      const walk = (node) => {
        for (const c of node.children) {
          if (matchesSimpleSelector(c, sel)) results.push(c);
          walk(c);
        }
      };
      walk(this);
      return results;
    }
    querySelector(sel) {
      return this.querySelectorAll(sel)[0] || null;
    }
    set innerHTML(html) {
      this._innerHTML = html;
      // For toast host static template, create a child span.code if present
      if (String(html).includes('class="code"')) {
        const codeSpan = new MockElement('span', { class: 'code' });
        this.appendChild(codeSpan);
      }
    }
    get innerHTML() {
      return this._innerHTML || '';
    }
  }

  function matchesSimpleSelector(el, sel) {
    const parts = sel.split(',').map((s) => s.trim());
    for (const part of parts) {
      if (part === '*') return true;
      if (part === 'input' && el.tagName === 'INPUT') return true;
      if (part === '.code' && el.classList.contains('code')) return true;
      if (part === 'button[type="submit"]' && el.tagName === 'BUTTON' && el.getAttribute('type') === 'submit') return true;
      if (part === 'button:not([type])' && el.tagName === 'BUTTON' && !el.hasAttribute('type')) return true;
      if (part === 'input[type="submit"]' && el.tagName === 'INPUT' && el.getAttribute('type') === 'submit') return true;
      if (part === 'input[type="text"]' && el.tagName === 'INPUT' && el.type === 'text') return true;
      if (part === 'input[type="tel"]' && el.tagName === 'INPUT' && el.type === 'tel') return true;
      if (part === 'input:not([type])' && el.tagName === 'INPUT' && !el.hasAttribute('type')) return true;
    }
    return false;
  }

  class MockHTMLInputElement extends MockElement {}
  class MockHTMLTextAreaElement extends MockElement {}

  const body = new MockElement('body');
  const documentMock = {
    body,
    readyState: 'complete',
    activeElement: null,
    createElement(tag) {
      return new MockElement(tag);
    },
    getElementById(id) {
      return body.querySelectorAll('*').find((el) => el.id === id) || null;
    },
    querySelectorAll(sel) {
      return body.querySelectorAll(sel);
    },
    contains(el) {
      return body.contains(el);
    },
    addEventListener() {},
  };

  const sentMessages = [];
  const runtimeListeners = [];
  const clipboardWrites = [];
  const windowListeners = new Map();

  const windowMock = {
    innerWidth: 1024,
    innerHeight: 768,
    location: { href: 'https://app.example.com/login', origin: 'https://app.example.com' },
    HTMLInputElement: MockHTMLInputElement,
    HTMLTextAreaElement: MockHTMLTextAreaElement,
    getComputedStyle(el) {
      if (el && el.attributes && el.attributes['data-hidden'] === 'true') {
        return { display: 'none', visibility: 'hidden', opacity: '0' };
      }
      return { display: 'block', visibility: 'visible', opacity: '1' };
    },
    addEventListener(type, fn) {
      if (!windowListeners.has(type)) windowListeners.set(type, []);
      windowListeners.get(type).push(fn);
    },
    removeEventListener(type, fn) {
      const list = windowListeners.get(type);
      if (!list) return;
      const idx = list.indexOf(fn);
      if (idx >= 0) list.splice(idx, 1);
    },
  };

  function FakeEvent(type, opts = {}) {
    this.type = type;
    Object.assign(this, opts);
  }

  const context = {
    document: documentMock,
    window: windowMock,
    HTMLInputElement: MockHTMLInputElement,
    HTMLTextAreaElement: MockHTMLTextAreaElement,
    navigator: {
      clipboard: {
        async writeText(text) {
          clipboardWrites.push(text);
        },
      },
    },
    chrome: {
      runtime: {
        lastError: null,
        sendMessage(msg, cb) {
          sentMessages.push(msg);
          if (msg.action === 'QUERY_CREDENTIALS' && cb) {
            cb({
              success: true,
              matches,
            });
          } else if (cb) {
            cb({ success: true });
          }
        },
        onMessage: {
          addListener(fn) {
            runtimeListeners.push(fn);
          },
        },
      },
    },
    Event: FakeEvent,
    InputEvent: FakeEvent,
    FocusEvent: FakeEvent,
    KeyboardEvent: FakeEvent,
    requestAnimationFrame: (fn) => setTimeout(fn, 0),
    cancelAnimationFrame: (id) => clearTimeout(id),
    setTimeout(fn, ms) {
      const t = setTimeout(fn, ms);
      if (t && typeof t.unref === 'function') t.unref();
      return t;
    },
    clearTimeout,
    console,
    module: { exports: {} },
    exports: {},
  };
  windowMock.document = documentMock;

  return {
    MockElement,
    MockHTMLInputElement,
    body,
    documentMock,
    windowMock,
    sentMessages,
    runtimeListeners,
    clipboardWrites,
    load() {
      vm.runInNewContext(contentSource, context, { filename: CONTENT_JS_PATH });
      return context.module.exports;
    },
  };
}

test('content.js detects login, shadow DOM, and split-digit OTP forms and fills split OTP boxes', () => {
  const dom = createMockDom();
  const form = new dom.MockElement('form');
  const userInput = new dom.MockHTMLInputElement('input', { type: 'email', name: 'email' });
  const passInput = new dom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  const hiddenSearch = new dom.MockHTMLInputElement('input', { type: 'search', name: 'q' });
  form.appendChild(hiddenSearch);
  form.appendChild(userInput);
  form.appendChild(passInput);
  dom.body.appendChild(form);

  // Split-digit 6-box OTP form inside open Shadow DOM
  const shadowHost = new dom.MockElement('div');
  const shadow = shadowHost.attachShadow({ mode: 'open' });
  const otpForm = new dom.MockElement('form');
  const otpBoxes = [];
  for (let i = 0; i < 6; i++) {
    const box = new dom.MockHTMLInputElement('input', {
      type: 'text',
      inputmode: 'numeric',
      maxlength: '1',
    });
    otpBoxes.push(box);
    otpForm.appendChild(box);
  }
  shadow.appendChild(otpForm);
  dom.body.appendChild(shadowHost);

  const api = dom.load();
  // init() already called findFormFields() and tracked fields; re-query with includeTracked
  const sets = api.findFormFields({ includeTracked: true });
  assert.equal(sets.length, 2);

  const loginSet = sets.find((s) => s.type === 'login');
  const otpSet = sets.find((s) => s.type === 'otp_only');
  assert.ok(loginSet);
  assert.equal(loginSet.usernameInput, userInput);
  assert.equal(loginSet.pwdInput, passInput);

  assert.ok(otpSet);
  assert.equal(otpSet.otpInputs.length, 6);

  api.applyAutofill(loginSet, { username: 'alice@example.com', password: 'Secret!' });
  assert.equal(userInput.value, 'alice@example.com');
  assert.equal(passInput.value, 'Secret!');

  api.applyAutofill(otpSet, { totp: '654321' });
  assert.equal(otpBoxes.map((b) => b.value).join(''), '654321');
  assert.equal(dom.clipboardWrites.at(-1), '654321');
});

test('content.js populates TOTP toast code safely via textContent without HTML injection', () => {
  const dom = createMockDom();
  const api = dom.load();
  api.showTotpToast('<img src=x>');
  const toastHost = dom.documentMock.getElementById('multipad-toast-host');
  assert.ok(toastHost);
  const codeSpan = toastHost._closedShadow.querySelector('.code');
  assert.ok(codeSpan);
  assert.equal(codeSpan.textContent, '<img src=x>');
  assert.equal(toastHost._closedShadow.innerHTML.includes('<img'), false);
});

test('content.js prunes disconnected badges and ignores self-mutations', () => {
  const dom = createMockDom();
  const form = new dom.MockElement('form');
  const passInput = new dom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  form.appendChild(passInput);
  dom.body.appendChild(form);

  const api = dom.load();
  assert.equal(api.getBadgeCount(), 1);

  const badgeHost = dom.body.children.find((c) => c.classList.contains('multipad-field-badge-host'));
  assert.ok(badgeHost);

  assert.equal(
    api.isSelfMutationOnly([{ target: dom.body, addedNodes: [badgeHost], removedNodes: [] }]),
    true
  );
  assert.equal(
    api.isSelfMutationOnly([{ target: dom.body, addedNodes: [form], removedNodes: [] }]),
    false
  );

  // Disconnect the password input (simulating SPA route swap)
  passInput.isConnected = false;
  api.pruneDisconnectedBadges();
  assert.equal(api.getBadgeCount(), 0);
  assert.equal(dom.body.children.some((c) => c.classList.contains('multipad-field-badge-host')), false);
});

test('content.js captures submission on button without explicit type inside <form>', async () => {
  const dom = createMockDom();
  const form = new dom.MockElement('form');
  const userInput = new dom.MockHTMLInputElement('input', { type: 'text', name: 'username' });
  const passInput = new dom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  const defaultBtn = new dom.MockElement('button'); // no type attribute -> HTML default is submit
  form.appendChild(userInput);
  form.appendChild(passInput);
  form.appendChild(defaultBtn);
  dom.body.appendChild(form);

  dom.load();
  userInput.value = 'bob';
  passInput.value = 'SuperSecret123';
  // Untrusted synthetic click from page JS must be ignored
  defaultBtn.dispatchEvent({ type: 'click', isTrusted: false });
  await new Promise((r) => setTimeout(r, 80));
  assert.equal(
    dom.sentMessages.some((m) => m.action === 'CAPTURE_CREDENTIAL'),
    false,
    'Untrusted synthetic click must NOT capture credentials'
  );

  // Trusted user click must trigger submission capture
  defaultBtn.dispatchEvent({ type: 'click', isTrusted: true });

  await new Promise((r) => setTimeout(r, 80));
  const capture = dom.sentMessages.find((m) => m.action === 'CAPTURE_CREDENTIAL');
  assert.ok(capture, 'Default <button> inside <form> must trigger submission capture');
  assert.equal(capture.username, 'bob');
  assert.equal(capture.password, 'SuperSecret123');
});

test('content.js badgeHost mousedown opens suggestions on unfocused input, toggles closed on second click, and re-opens when focused', () => {
  const dom = createMockDom();
  dom.MockElement.prototype.focus = function () {
    if (dom.documentMock.activeElement !== this) {
      dom.documentMock.activeElement = this;
      this.dispatchEvent({ type: 'focus' });
    }
  };

  const form = new dom.MockElement('form');
  const userInput = new dom.MockHTMLInputElement('input', { type: 'text', name: 'username' });
  const passInput = new dom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  form.appendChild(userInput);
  form.appendChild(passInput);
  dom.body.appendChild(form);

  dom.load();
  const badgeHost = dom.body.children.find((c) => c.classList.contains('multipad-field-badge-host'));
  assert.ok(badgeHost, 'Badge host should be attached');

  // Untrusted synthetic mousedown/focus from page JS must NOT open dropdown
  badgeHost.dispatchEvent({ type: 'mousedown', isTrusted: false, preventDefault() {}, stopPropagation() {} });
  assert.equal(dom.documentMock.getElementById('multipad-autofill-host'), null);

  // Unfocused trusted click -> focuses input, opens dropdown, does NOT immediately close
  assert.equal(dom.documentMock.activeElement, null);
  badgeHost.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  assert.equal(dom.documentMock.activeElement, passInput);
  assert.ok(
    dom.documentMock.getElementById('multipad-autofill-host'),
    'Clicking badge on unfocused input must open #multipad-autofill-host'
  );
  assert.equal(
    dom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length,
    1,
    'QUERY_CREDENTIALS must be sent once on first badge click'
  );

  // Second trusted click while open -> closes dropdown
  badgeHost.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  assert.equal(
    dom.documentMock.getElementById('multipad-autofill-host'),
    null,
    'Second badge click must close #multipad-autofill-host'
  );

  // Third trusted click while input is already focused -> re-opens dropdown
  badgeHost.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  assert.ok(
    dom.documentMock.getElementById('multipad-autofill-host'),
    'Third badge click while already focused must re-open #multipad-autofill-host'
  );
});

test('content.js badgeHost mousedown on unfocused input sends QUERY_CREDENTIALS at most once when credentials are empty', () => {
  const dom = createMockDom({ matches: [] });
  dom.MockElement.prototype.focus = function () {
    if (dom.documentMock.activeElement !== this) {
      dom.documentMock.activeElement = this;
      this.dispatchEvent({ type: 'focus' });
    }
  };

  const form = new dom.MockElement('form');
  const userInput = new dom.MockHTMLInputElement('input', { type: 'text', name: 'username' });
  const passInput = new dom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  form.appendChild(userInput);
  form.appendChild(passInput);
  dom.body.appendChild(form);

  dom.load();
  const badgeHost = dom.body.children.find((c) => c.classList.contains('multipad-field-badge-host'));
  assert.ok(badgeHost, 'Badge host should be attached');

  // Record query count after init()
  const beforeClick = dom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length;

  // Clicking badge on unfocused input with empty credentials must query at most once
  badgeHost.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  const afterClick = dom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length;
  assert.equal(dom.documentMock.activeElement, passInput);
  assert.equal(
    afterClick - beforeClick,
    1,
    'Unfocused badge click with empty credentials must not send duplicate QUERY_CREDENTIALS'
  );
  assert.equal(dom.documentMock.getElementById('multipad-autofill-host'), null);
});

test('content.js Shadow DOM badgeHost mousedown sends QUERY_CREDENTIALS exactly once when empty and opens/toggles cleanly when non-empty', () => {
  const attachShadowFocusSupport = (dom) => {
    dom.MockElement.prototype.focus = function () {
      const root = typeof this.getRootNode === 'function' ? this.getRootNode() : null;
      if (root && root.host) {
        if (root.activeElement !== this) {
          dom.documentMock.activeElement = root.host;
          root.activeElement = this;
          this.dispatchEvent({ type: 'focus' });
        }
      } else if (dom.documentMock.activeElement !== this) {
        dom.documentMock.activeElement = this;
        this.dispatchEvent({ type: 'focus' });
      }
    };
  };

  // Case A: empty matches inside open ShadowRoot -> exactly 1 QUERY_CREDENTIALS on mousedown
  const emptyDom = createMockDom({ matches: [] });
  attachShadowFocusSupport(emptyDom);
  const emptyShadowHost = new emptyDom.MockElement('div');
  const emptyShadow = emptyShadowHost.attachShadow({ mode: 'open' });
  emptyShadow.activeElement = null;
  const emptyForm = new emptyDom.MockElement('form');
  const emptyPass = new emptyDom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  emptyForm.appendChild(emptyPass);
  emptyShadow.appendChild(emptyForm);
  emptyDom.body.appendChild(emptyShadowHost);

  emptyDom.load();
  const emptyBadge = emptyDom.body.children.find((c) => c.classList.contains('multipad-field-badge-host'));
  assert.ok(emptyBadge, 'Badge host should be attached for Shadow DOM input');

  const beforeEmptyClick = emptyDom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length;
  emptyBadge.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  const afterEmptyClick = emptyDom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length;

  assert.equal(emptyDom.documentMock.activeElement, emptyShadowHost);
  assert.equal(emptyShadow.activeElement, emptyPass);
  assert.equal(
    afterEmptyClick - beforeEmptyClick,
    1,
    'Shadow DOM unfocused badge click with empty credentials must send QUERY_CREDENTIALS exactly once'
  );
  assert.equal(emptyDom.documentMock.getElementById('multipad-autofill-host'), null);

  // Case B: non-empty matches inside open ShadowRoot -> opens, toggles closed, re-opens while shadow input focused
  const fullDom = createMockDom();
  attachShadowFocusSupport(fullDom);
  const fullShadowHost = new fullDom.MockElement('div');
  const fullShadow = fullShadowHost.attachShadow({ mode: 'open' });
  fullShadow.activeElement = null;
  const fullForm = new fullDom.MockElement('form');
  const fullPass = new fullDom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  fullForm.appendChild(fullPass);
  fullShadow.appendChild(fullForm);
  fullDom.body.appendChild(fullShadowHost);

  fullDom.load();
  const fullBadge = fullDom.body.children.find((c) => c.classList.contains('multipad-field-badge-host'));
  assert.ok(fullBadge, 'Badge host should be attached for Shadow DOM input');

  const beforeFullClick = fullDom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length;
  fullBadge.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  const afterFullClick = fullDom.sentMessages.filter((m) => m.action === 'QUERY_CREDENTIALS').length;

  assert.equal(fullDom.documentMock.activeElement, fullShadowHost);
  assert.equal(fullShadow.activeElement, fullPass);
  assert.equal(
    afterFullClick,
    beforeFullClick,
    'Non-empty fresh cache should open dropdown without redundant QUERY_CREDENTIALS'
  );
  assert.equal(
    afterFullClick,
    1,
    'Total QUERY_CREDENTIALS across init and Shadow DOM badge click should be 1'
  );
  assert.ok(
    fullDom.documentMock.getElementById('multipad-autofill-host'),
    'Shadow DOM badge click must open #multipad-autofill-host'
  );

  // Second click toggles closed
  fullBadge.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  assert.equal(fullDom.documentMock.getElementById('multipad-autofill-host'), null);

  // Third click while shadow input remains focused re-opens dropdown
  fullBadge.dispatchEvent({ type: 'mousedown', isTrusted: true, preventDefault() {}, stopPropagation() {} });
  assert.ok(
    fullDom.documentMock.getElementById('multipad-autofill-host'),
    'Third click while Shadow DOM input is focused must re-open #multipad-autofill-host'
  );
});

test('content.js blocks synthetic page JS keydown/focus events from triggering password/TOTP fill', () => {
  const dom = createMockDom();
  const form = new dom.MockElement('form');
  const userInput = new dom.MockHTMLInputElement('input', { type: 'text', name: 'username' });
  const passInput = new dom.MockHTMLInputElement('input', { type: 'password', name: 'password' });
  form.appendChild(userInput);
  form.appendChild(passInput);
  dom.body.appendChild(form);
  dom.load();

  // Synthetic focus from page JS must not open dropdown
  passInput.dispatchEvent({ type: 'focus', isTrusted: false });
  assert.equal(dom.documentMock.getElementById('multipad-autofill-host'), null);

  // Open dropdown via trusted user focus
  passInput.dispatchEvent({ type: 'focus', isTrusted: true });
  assert.ok(dom.documentMock.getElementById('multipad-autofill-host'));

  // Malicious page JS attempts synthetic ArrowDown + Enter to exfiltrate credentials
  passInput.dispatchEvent({ type: 'keydown', key: 'ArrowDown', isTrusted: false, preventDefault() {} });
  passInput.dispatchEvent({ type: 'keydown', key: 'Enter', isTrusted: false, preventDefault() {} });
  assert.equal(passInput.value, '', 'Untrusted keydown must NEVER fill password');
  assert.equal(dom.clipboardWrites.length, 0, 'Untrusted keydown must NEVER copy TOTP');
});

test('content.js FILL_GENERATED_PASSWORD refuses to write password into username/email input when no password field exists', () => {
  const dom = createMockDom();
  const form = new dom.MockElement('form');
  const emailInput = new dom.MockHTMLInputElement('input', { type: 'email', name: 'email' });
  form.appendChild(emailInput);
  dom.body.appendChild(form);
  dom.documentMock.activeElement = emailInput;
  dom.load();

  let response = null;
  dom.runtimeListeners[0](
    { action: 'FILL_GENERATED_PASSWORD', password: 'GeneratedSuperSecret!99' },
    {},
    (res) => {
      response = res;
    }
  );
  assert.equal(response.success, false);
  assert.equal(emailInput.value, '', 'Password must NEVER be written into email/username field');
});
