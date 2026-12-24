// MultiPad Content Script (Form Detection, Autofill & Submission Capture)
// MultiPad v1.4.0 — Features 7, 8, 9, 10

(() => {
  let matchedCredentials = [];
  let lastFetchedAt = 0;
  let overlayHost = null;
  let autofillDropdownEl = null;
  let activeTargetInput = null;
  let activeFieldSet = null;
  let selectedDropdownIndex = -1;
  let rafPositionId = null;
  let blurTimer = null;
  let lastIdentifiedUsername = '';
  const badgeRegistry = [];
  let badgeWindowListenersAttached = false;
  let badgeMousedownFocusTarget = null;
  let badgeMousedownFocusHandled = false;

  function getDeepActiveElement(target) {
    const root = target && typeof target.getRootNode === 'function' ? target.getRootNode() : null;
    let active = root && root.activeElement ? root.activeElement : null;
    if (!active && typeof document !== 'undefined') {
      active = document.activeElement || null;
    }
    while (active && active.shadowRoot && active.shadowRoot.activeElement) {
      active = active.shadowRoot.activeElement;
    }
    return active;
  }

  // ---------------------------------------------------------------------------
  // Feature 8: Decoupled DOM Scanners & Shadow DOM Traversal
  // ---------------------------------------------------------------------------

  function isVisible(el) {
    if (!el) return false;
    try {
      const style = window.getComputedStyle(el);
      return (
        style.display !== 'none' &&
        style.visibility !== 'hidden' &&
        style.opacity !== '0'
      );
    } catch (_) {
      return false;
    }
  }

  function collectInputsAcrossShadowDom(root = document) {
    const allInputs = [];
    const visitedRoots = new Set();

    function walk(node) {
      if (!node || visitedRoots.has(node) || typeof node.querySelectorAll !== 'function') {
        return;
      }
      visitedRoots.add(node);
      const inputs = node.querySelectorAll('input');
      for (let i = 0; i < inputs.length; i++) {
        allInputs.push(inputs[i]);
      }
      const allEls = node.querySelectorAll('*');
      for (let i = 0; i < allEls.length; i++) {
        if (allEls[i].shadowRoot) {
          walk(allEls[i].shadowRoot);
        }
      }
    }

    walk(root);
    return allInputs;
  }

  function isSearchLikeInput(el) {
    const name = (el.name || '').toLowerCase();
    const id = (el.id || '').toLowerCase();
    const role = (el.getAttribute && el.getAttribute('role') ? el.getAttribute('role') : '').toLowerCase();
    return (
      el.type === 'search' ||
      role === 'searchbox' ||
      name === 'q' ||
      name === 'search' ||
      name.includes('search') ||
      id.includes('search')
    );
  }

  function findPasswordInputs(root = document, precollected = null) {
    const candidates = precollected || collectInputsAcrossShadowDom(root);
    return candidates.filter((el) => {
      if (!el || el.type !== 'password') return false;
      if (el.disabled || el.readOnly) return false;
      if (el.hasAttribute && (el.hasAttribute('disabled') || el.hasAttribute('readonly'))) {
        return false;
      }
      return isVisible(el);
    });
  }

  const OTP_SELECTOR = [
    'input[autocomplete="one-time-code"]',
    'input[name*="otp" i]',
    'input[name*="totp" i]',
    'input[name*="2fa" i]',
    'input[name*="two_factor" i]',
    'input[name*="verification" i]',
    'input[name*="security_code" i]',
    'input[name*="auth_code" i]',
    'input[id*="otp" i]',
    'input[id*="totp" i]',
    'input[id*="2fa" i]',
    'input[id*="verification" i]',
    'input[inputmode="numeric"][maxlength="6"]',
    'input[inputmode="numeric"][maxlength="8"]',
    'input[pattern*="[0-9]"][maxlength="6"]',
  ].join(',');

  function matchesOtpSelector(el) {
    if (typeof el.matches === 'function') {
      try {
        if (el.matches(OTP_SELECTOR)) return true;
      } catch (_) {}
    }
    const ac = (el.getAttribute && el.getAttribute('autocomplete')) || '';
    const name = (el.name || '').toLowerCase();
    const id = (el.id || '').toLowerCase();
    const inputMode = (el.getAttribute && el.getAttribute('inputmode')) || '';
    const pattern = (el.getAttribute && el.getAttribute('pattern')) || '';
    const maxLen = String(el.getAttribute && el.getAttribute('maxlength') || el.maxLength || '');
    if (ac === 'one-time-code') return true;
    const tokens = ['otp', 'totp', '2fa', 'two_factor', 'verification', 'security_code', 'auth_code'];
    for (const tok of tokens) {
      if (name.includes(tok) || id.includes(tok)) return true;
    }
    if (inputMode === 'numeric' && (maxLen === '6' || maxLen === '8')) return true;
    if (pattern.includes('[0-9]') && maxLen === '6') return true;
    return false;
  }

  function isSplitOtpDigitBox(el) {
    if (!el || el.disabled || el.readOnly) return false;
    if (el.type === 'hidden' || el.type === 'password' || isSearchLikeInput(el)) return false;
    if (!isVisible(el)) return false;
    const rawMaxLen = el.getAttribute ? el.getAttribute('maxlength') : null;
    const maxLen = rawMaxLen !== null ? parseInt(rawMaxLen, 10) : el.maxLength;
    if (maxLen !== 1) return false;
    const type = (el.type || 'text').toLowerCase();
    return type === 'text' || type === 'tel' || type === 'number';
  }

  function findOtpInputs(root = document, precollected = null) {
    const candidates = precollected || collectInputsAcrossShadowDom(root);
    return candidates.filter((el) => {
      if (!isVisible(el) || el.type === 'hidden' || el.type === 'password') return false;
      if (isSearchLikeInput(el)) return false;
      return matchesOtpSelector(el);
    });
  }

  function findSplitOtpGroups(candidates, excludedSet) {
    const groupsByContainer = new Map();
    for (const el of candidates) {
      if (excludedSet && excludedSet.has(el)) continue;
      if (!isSplitOtpDigitBox(el)) continue;
      const container = el.form || (el.closest && el.closest('form')) || el.parentElement || document;
      if (!groupsByContainer.has(container)) {
        groupsByContainer.set(container, []);
      }
      groupsByContainer.get(container).push(el);
    }
    const validGroups = [];
    for (const group of groupsByContainer.values()) {
      if (group.length >= 4 && group.length <= 8) {
        validGroups.push(group);
      }
    }
    return validGroups;
  }

  const IDENTITY_SELECTOR = [
    'input[autocomplete="username"]',
    'input[autocomplete="email"]',
    'input[name="username" i]',
    'input[name="login" i]',
    'input[name="email" i]',
    'input[name="identifier" i]',
    'input[id="username" i]',
    'input[id="login" i]',
    'input[id="email" i]',
    'input[id="identifierId" i]',
    'input[type="email"]',
    'input[autocomplete*="username" i]',
    'input[name*="user" i]',
    'input[id*="user" i]',
    'input[name*="login" i]',
    'input[id*="login" i]',
    'input[name*="email" i]',
    'input[id*="email" i]',
    'input[type="tel"]',
  ].join(',');

  function matchesIdentitySelector(el) {
    if (typeof el.matches === 'function') {
      try {
        if (el.matches(IDENTITY_SELECTOR)) return true;
      } catch (_) {}
    }
    const ac = ((el.getAttribute && el.getAttribute('autocomplete')) || '').toLowerCase();
    const name = (el.name || '').toLowerCase();
    const id = (el.id || '').toLowerCase();
    const type = (el.type || '').toLowerCase();
    if (type === 'email' || type === 'tel') return true;
    if (ac.includes('username') || ac === 'email') return true;
    const keys = ['user', 'login', 'email', 'identifier'];
    return keys.some((k) => name.includes(k) || id.includes(k));
  }

  function findIdentityInputs(root = document, precollected = null) {
    const candidates = precollected || collectInputsAcrossShadowDom(root);
    return candidates.filter((el) => {
      if (!isVisible(el) || el.type === 'hidden' || el.type === 'password') return false;
      if (isSearchLikeInput(el)) return false;
      return matchesIdentitySelector(el);
    });
  }

  function findFormFields(options = { includeTracked: false }) {
    const includeTracked = options && options.includeTracked === true;
    const allInputs = collectInputsAcrossShadowDom(document);
    const passwordInputs = findPasswordInputs(document, allInputs);
    const otpInputs = findOtpInputs(document, allInputs);
    const identityInputs = findIdentityInputs(document, allInputs);

    const fieldSets = [];
    const processedInputs = new Set();

    // 1. Process password inputs (standard login or password_only Step 2)
    for (const pwdInput of passwordInputs) {
      if (!includeTracked && pwdInput.dataset.multipadTracked) continue;
      pwdInput.dataset.multipadTracked = 'true';
      processedInputs.add(pwdInput);

      const rootScope = pwdInput.getRootNode ? pwdInput.getRootNode() : document;
      const form = pwdInput.form || (pwdInput.closest && pwdInput.closest('form')) || null;
      let usernameInput = null;

      if (form) {
        usernameInput = identityInputs.find((i) => form.contains(i) && i !== pwdInput);
        if (!usernameInput) {
          const generalCandidates = Array.from(
            form.querySelectorAll('input[type="text"], input[type="tel"], input:not([type])')
          );
          usernameInput = generalCandidates.find(
            (c) =>
              c !== pwdInput &&
              isVisible(c) &&
              !processedInputs.has(c) &&
              !isSearchLikeInput(c)
          );
        }
      }

      if (!usernameInput) {
        usernameInput = identityInputs.find(
          (i) => rootScope.contains(i) && i !== pwdInput && !processedInputs.has(i)
        );
      }

      if (usernameInput) {
        usernameInput.dataset.multipadTracked = 'true';
        processedInputs.add(usernameInput);
      }

      fieldSets.push({
        form,
        type: usernameInput ? 'login' : 'password_only',
        usernameInput: usernameInput || null,
        pwdInput: pwdInput,
        otpInput: null,
        otpInputs: null,
        primaryInput: pwdInput,
      });
    }

    // 2. Process split-digit OTP input groups (maxlength="1" x 4..8)
    const splitOtpGroups = findSplitOtpGroups(allInputs, processedInputs);
    for (const group of splitOtpGroups) {
      const lead = group[0];
      if (!includeTracked && lead.dataset.multipadTracked) {
        group.forEach((box) => processedInputs.add(box));
        continue;
      }
      group.forEach((box) => {
        box.dataset.multipadTracked = 'true';
        processedInputs.add(box);
      });
      const form = lead.form || (lead.closest && lead.closest('form')) || null;
      fieldSets.push({
        form,
        type: 'otp_only',
        usernameInput: null,
        pwdInput: null,
        otpInput: lead,
        otpInputs: group,
        primaryInput: lead,
      });
    }

    // 3. Process standalone OTP / 2FA inputs
    for (const otpInput of otpInputs) {
      if (processedInputs.has(otpInput)) continue;
      if (!includeTracked && otpInput.dataset.multipadTracked) continue;
      otpInput.dataset.multipadTracked = 'true';
      processedInputs.add(otpInput);

      const form = otpInput.form || (otpInput.closest && otpInput.closest('form')) || null;
      fieldSets.push({
        form,
        type: 'otp_only',
        usernameInput: null,
        pwdInput: null,
        otpInput: otpInput,
        otpInputs: [otpInput],
        primaryInput: otpInput,
      });
    }

    // 4. Process standalone identity inputs (Step 1 of multi-step login)
    for (const idInput of identityInputs) {
      if (processedInputs.has(idInput)) continue;
      if (!includeTracked && idInput.dataset.multipadTracked) continue;
      idInput.dataset.multipadTracked = 'true';
      processedInputs.add(idInput);

      const form = idInput.form || (idInput.closest && idInput.closest('form')) || null;
      fieldSets.push({
        form,
        type: 'identity_only',
        usernameInput: idInput,
        pwdInput: null,
        otpInput: null,
        otpInputs: null,
        primaryInput: idInput,
      });
    }

    return fieldSets;
  }

  // ---------------------------------------------------------------------------
  // Feature 7: Reactive Framework Autofill Injection
  // ---------------------------------------------------------------------------

  function injectFieldValue(element, value) {
    if (!element || value == null) return;

    // 1. Check contenteditable elements
    if (element.isContentEditable) {
      try {
        element.focus({ preventScroll: true });
        document.execCommand('selectAll', false, null);
        document.execCommand('insertText', false, value);
        element.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        element.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
      } catch (_) {}
      return;
    }

    // 2. Focus element without scrolling viewport
    try {
      element.focus({ preventScroll: true });
    } catch (_) {}
    element.dispatchEvent(new FocusEvent('focus', { bubbles: true, composed: true }));

    // 3. Reset React 16+ _valueTracker to guarantee synthetic onChange fires
    if (element._valueTracker) {
      element._valueTracker.setValue('');
    }

    // 4. Invoke native prototype property descriptor value setter
    const proto =
      element instanceof HTMLTextAreaElement
        ? window.HTMLTextAreaElement.prototype
        : window.HTMLInputElement.prototype;

    const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
    const nativeSetter = descriptor ? descriptor.set : null;

    if (nativeSetter) {
      nativeSetter.call(element, value);
    } else {
      element.value = value;
    }

    // 5. Dispatch synthetic InputEvent with composed: true
    let inputEvent;
    try {
      inputEvent = new InputEvent('input', {
        bubbles: true,
        cancelable: true,
        composed: true,
        inputType: 'insertReplacementText',
        data: value,
      });
    } catch (_) {
      inputEvent = new Event('input', { bubbles: true, cancelable: true, composed: true });
    }
    element.dispatchEvent(inputEvent);

    // 6. Dispatch synthetic change event
    element.dispatchEvent(
      new Event('change', { bubbles: true, cancelable: true, composed: true })
    );

    // 7. Dispatch keydown & keyup for legacy validation handlers
    try {
      element.dispatchEvent(
        new KeyboardEvent('keydown', {
          bubbles: true,
          cancelable: true,
          composed: true,
          key: 'Unidentified',
        })
      );
      element.dispatchEvent(
        new KeyboardEvent('keyup', {
          bubbles: true,
          cancelable: true,
          composed: true,
          key: 'Unidentified',
        })
      );
    } catch (_) {}

    // 8. Dispatch blur event to trigger Angular touched state (ng-touched)
    element.dispatchEvent(new FocusEvent('blur', { bubbles: true, composed: true }));
  }

  // ---------------------------------------------------------------------------
  // Feature 10: Automated TOTP Auto-Copy & Clipboard Notification Toast
  // ---------------------------------------------------------------------------

  async function copyTotpToClipboard(totpCode) {
    if (!totpCode) return false;
    try {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        await navigator.clipboard.writeText(totpCode);
        return true;
      }
    } catch (err) {
      console.warn('MultiPad: clipboard copy failed', err);
    }
    return false;
  }

  function formatOtpCode(code) {
    const clean = String(code || '').trim();
    if (clean.length === 6) return `${clean.slice(0, 3)} ${clean.slice(3)}`;
    if (clean.length === 8) return `${clean.slice(0, 4)} ${clean.slice(4)}`;
    return clean;
  }

  function showTotpToast(totpCode) {
    if (!totpCode) return;
    const existing = document.getElementById('multipad-toast-host');
    if (existing) existing.remove();

    const toastHost = document.createElement('div');
    toastHost.id = 'multipad-toast-host';
    toastHost.style.cssText =
      'position: fixed; top: 20px; right: 20px; z-index: 2147483647; pointer-events: none;';

    const shadow = toastHost.attachShadow({ mode: 'closed' });
    const formattedCode = formatOtpCode(totpCode);

    shadow.innerHTML = `
      <style>
        .toast {
          display: flex;
          align-items: center;
          gap: 12px;
          background: #1E293B;
          color: #F8FAFC;
          border: 1px solid #334155;
          border-radius: 8px;
          padding: 10px 16px;
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
          font-size: 13px;
          box-shadow: 0 8px 24px rgba(0, 0, 0, 0.45);
          pointer-events: auto;
          animation: slideIn 0.25s cubic-bezier(0.16, 1, 0.3, 1) forwards;
        }
        @keyframes slideIn {
          from { transform: translateY(-16px); opacity: 0; }
          to { transform: translateY(0); opacity: 1; }
        }
        .icon {
          font-size: 18px;
        }
        .content {
          display: flex;
          flex-direction: column;
          gap: 2px;
        }
        .title {
          font-weight: 600;
          color: #818CF8;
          font-size: 11px;
          text-transform: uppercase;
          letter-spacing: 0.5px;
        }
        .code-row {
          display: flex;
          align-items: center;
          gap: 8px;
        }
        .code {
          font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
          font-weight: 700;
          font-size: 14px;
          color: #10B981;
          letter-spacing: 1px;
        }
        .badge {
          font-size: 11px;
          color: #94A3B8;
        }
      </style>
      <div class="toast">
        <div class="icon">🛡️</div>
        <div class="content">
          <div class="title">MultiPad 2FA</div>
          <div class="code-row">
            <span class="code"></span>
            <span class="badge">Copied to clipboard</span>
          </div>
        </div>
      </div>
    `;

    const codeEl = shadow.querySelector('.code');
    if (codeEl) {
      codeEl.textContent = formattedCode;
    }

    document.body.appendChild(toastHost);
    setTimeout(() => {
      if (toastHost.parentNode) toastHost.parentNode.removeChild(toastHost);
    }, 3500);
  }

  function applyAutofill(fieldSetOrTarget, credential) {
    if (!credential) return;

    let usernameInput = null;
    let pwdInput = null;
    let otpInput = null;
    let otpInputs = null;

    if (fieldSetOrTarget && fieldSetOrTarget.primaryInput) {
      usernameInput = fieldSetOrTarget.usernameInput;
      pwdInput = fieldSetOrTarget.pwdInput;
      otpInput = fieldSetOrTarget.otpInput;
      otpInputs = fieldSetOrTarget.otpInputs;
    } else if (fieldSetOrTarget) {
      usernameInput = fieldSetOrTarget;
    }

    // Autofill username / identity
    if (usernameInput && credential.username) {
      injectFieldValue(usernameInput, credential.username);
      lastIdentifiedUsername = credential.username;
    }

    // Autofill password
    if (pwdInput && credential.password) {
      injectFieldValue(pwdInput, credential.password);
    }

    // Autofill OTP (split-digit boxes or single input)
    if (credential.totp) {
      const totpStr = String(credential.totp);
      if (Array.isArray(otpInputs) && otpInputs.length > 1) {
        const digits = totpStr.replace(/\s+/g, '').split('');
        otpInputs.forEach((box, idx) => {
          if (idx < digits.length) {
            injectFieldValue(box, digits[idx]);
          }
        });
      } else if (otpInput) {
        injectFieldValue(otpInput, totpStr);
      }
    }

    // Copy live TOTP to clipboard and display toast notification
    if (credential.totp) {
      copyTotpToClipboard(credential.totp);
      showTotpToast(credential.totp);
    }

    hideSuggestions();
  }

  // ---------------------------------------------------------------------------
  // Feature 9: In-Field Shield Badge & Floating Fixed-Position Dropdown
  // ---------------------------------------------------------------------------

  function positionBadgeEntry(entry) {
    const { input, badgeHost } = entry;
    if (!input || !input.isConnected) {
      if (badgeHost && badgeHost.parentNode) {
        badgeHost.parentNode.removeChild(badgeHost);
      }
      return false;
    }
    if (!isVisible(input)) {
      badgeHost.style.display = 'none';
      return true;
    }
    const rect = input.getBoundingClientRect();
    if (!rect || rect.width === 0 || rect.height === 0) {
      badgeHost.style.display = 'none';
      return true;
    }
    const innerW = window.innerWidth || 1024;
    const innerH = window.innerHeight || 768;
    if (
      rect.bottom < 0 ||
      rect.top > innerH ||
      rect.right < 0 ||
      rect.left > innerW
    ) {
      badgeHost.style.display = 'none';
      return true;
    }
    badgeHost.style.display = 'flex';
    badgeHost.style.top = `${rect.top + (rect.height - 22) / 2}px`;
    badgeHost.style.left = `${rect.right - 26}px`;
    return true;
  }

  function pruneDisconnectedBadges() {
    for (let i = badgeRegistry.length - 1; i >= 0; i--) {
      const entry = badgeRegistry[i];
      if (!entry.input || !entry.input.isConnected) {
        if (entry.badgeHost && entry.badgeHost.parentNode) {
          entry.badgeHost.parentNode.removeChild(entry.badgeHost);
        }
        badgeRegistry.splice(i, 1);
      }
    }
  }

  function repositionAllBadges() {
    for (let i = badgeRegistry.length - 1; i >= 0; i--) {
      const alive = positionBadgeEntry(badgeRegistry[i]);
      if (!alive) {
        badgeRegistry.splice(i, 1);
      }
    }
  }

  function ensureBadgeWindowListeners() {
    if (badgeWindowListenersAttached || typeof window === 'undefined') return;
    badgeWindowListenersAttached = true;
    window.addEventListener('scroll', repositionAllBadges, { capture: true, passive: true });
    window.addEventListener('resize', repositionAllBadges, { passive: true });
  }

  function attachFieldBadge(input, fieldSet) {
    if (input.dataset.multipadBadgeAttached) return;
    input.dataset.multipadBadgeAttached = 'true';

    const badgeHost = document.createElement('div');
    badgeHost.className = 'multipad-field-badge-host';
    badgeHost.dataset.multipadBadge = 'true';
    badgeHost.style.cssText =
      'position: fixed; z-index: 2147483646; width: 22px; height: 22px; cursor: pointer; pointer-events: auto; display: flex; align-items: center; justify-content: center;';

    const shadow = badgeHost.attachShadow({ mode: 'closed' });
    shadow.innerHTML = `
      <style>
        :host {
          all: initial;
          display: flex;
          align-items: center;
          justify-content: center;
          cursor: pointer;
        }
        .shield-btn {
          width: 18px;
          height: 18px;
          display: flex;
          align-items: center;
          justify-content: center;
          border-radius: 4px;
          transition: transform 0.15s ease, opacity 0.15s ease;
          opacity: 0.75;
          user-select: none;
        }
        .shield-btn:hover {
          opacity: 1.0;
          transform: scale(1.15);
        }
        svg {
          width: 16px;
          height: 16px;
          fill: #818CF8;
          filter: drop-shadow(0 1px 2px rgba(0,0,0,0.3));
        }
      </style>
      <div class="shield-btn" title="MultiPad Autofill">
        <svg viewBox="0 0 24 24">
          <path d="M12 2L4 5v6.09c0 5.05 3.41 9.76 8 10.91 4.59-1.15 8-5.86 8-10.91V5l-8-3zm0 2.18l6 2.25v4.66c0 4.12-2.73 7.96-6 8.98-3.27-1.02-6-4.86-6-8.98V6.43l6-2.25z"/>
          <path d="M12 6.5a2.5 2.5 0 0 0-2.5 2.5c0 1.05.65 1.95 1.57 2.31v3.19a.93.93 0 0 0 1.86 0v-3.19c.92-.36 1.57-1.26 1.57-2.31a2.5 2.5 0 0 0-2.5-2.5z"/>
        </svg>
      </div>
    `;

    const entry = { input, badgeHost, fieldSet };
    badgeHost.addEventListener('mousedown', (e) => {
      if (!e || e.isTrusted !== true) return;
      e.preventDefault();
      e.stopPropagation();
      const wasOpenForInput = Boolean(overlayHost && activeTargetInput === input);
      if (wasOpenForInput) {
        hideSuggestions();
        return;
      }
      const wasFocused = getDeepActiveElement(input) === input;
      badgeMousedownFocusTarget = input;
      badgeMousedownFocusHandled = false;
      try {
        input.focus();
      } finally {
        badgeMousedownFocusTarget = null;
      }
      const focusDidRun = badgeMousedownFocusHandled;
      badgeMousedownFocusHandled = false;
      if (
        !focusDidRun &&
        !(overlayHost && activeTargetInput === input) &&
        (wasFocused || getDeepActiveElement(input) !== input)
      ) {
        openOrRefreshSuggestions(input, fieldSet);
      }
    });

    document.body.appendChild(badgeHost);
    badgeRegistry.push(entry);
    positionBadgeEntry(entry);
    ensureBadgeWindowListeners();
  }

  function updateDropdownPosition() {
    if (!activeTargetInput || !autofillDropdownEl || !overlayHost) return;

    if (!activeTargetInput.isConnected || !isVisible(activeTargetInput)) {
      hideSuggestions();
      return;
    }

    const rect = activeTargetInput.getBoundingClientRect();
    const innerW = window.innerWidth || 1024;
    const innerH = window.innerHeight || 768;

    // Only close if element is scrolled far offscreen in a real browser with non-zero dimensions
    if (
      (rect.width > 0 || rect.height > 0) &&
      (rect.bottom < -100 ||
        rect.top > innerH + 100 ||
        rect.right < -100 ||
        rect.left > innerW + 100)
    ) {
      hideSuggestions();
      return;
    }

    const dropdownWidth = 260;
    const dropdownHeight = autofillDropdownEl.offsetHeight || 180;

    // Viewport-relative horizontal clamping
    let left = rect.left;
    if (left + dropdownWidth > innerW - 8) {
      left = Math.max(8, innerW - dropdownWidth - 8);
    }
    if (left < 8) left = 8;

    // Viewport-relative vertical collision detection (flip above input if bottom space < 220px)
    let top = rect.bottom + 4;
    const spaceBelow = innerH - rect.bottom;
    if (spaceBelow < 220 && rect.top > dropdownHeight + 8) {
      top = rect.top - dropdownHeight - 4;
    }

    autofillDropdownEl.style.top = `${top}px`;
    autofillDropdownEl.style.left = `${left}px`;
  }

  function schedulePositionUpdate() {
    if (rafPositionId) cancelAnimationFrame(rafPositionId);
    rafPositionId = requestAnimationFrame(updateDropdownPosition);
  }

  function highlightSelectedItem(items) {
    items.forEach((item, idx) => {
      if (idx === selectedDropdownIndex) {
        item.style.background = '#334155';
        item.style.outline = '1px solid #818CF8';
      } else {
        item.style.background = 'transparent';
        item.style.outline = 'none';
      }
    });
  }

  function handleInputKeydown(e) {
    if (!e || e.isTrusted !== true) return;
    if (!overlayHost || matchedCredentials.length === 0) return;

    const items = overlayHost._credentialItems || [];

    if (e.key === 'ArrowDown') {
      e.preventDefault();
      selectedDropdownIndex = (selectedDropdownIndex + 1) % items.length;
      highlightSelectedItem(items);
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      selectedDropdownIndex =
        selectedDropdownIndex <= 0 ? items.length - 1 : selectedDropdownIndex - 1;
      highlightSelectedItem(items);
    } else if (e.key === 'Enter') {
      if (selectedDropdownIndex >= 0 && selectedDropdownIndex < matchedCredentials.length) {
        e.preventDefault();
        applyAutofill(activeFieldSet, matchedCredentials[selectedDropdownIndex]);
      }
    } else if (e.key === 'Tab') {
      if (selectedDropdownIndex >= 0 && selectedDropdownIndex < matchedCredentials.length) {
        applyAutofill(activeFieldSet, matchedCredentials[selectedDropdownIndex]);
      } else {
        hideSuggestions();
      }
    } else if (e.key === 'Escape') {
      e.preventDefault();
      hideSuggestions();
    }
  }

  function showSuggestions(targetInput, fieldSet) {
    if (blurTimer) {
      clearTimeout(blurTimer);
      blurTimer = null;
    }
    hideSuggestions();
    if (matchedCredentials.length === 0) return;

    activeTargetInput = targetInput;
    activeFieldSet = fieldSet;
    selectedDropdownIndex = -1;

    overlayHost = document.createElement('div');
    overlayHost.id = 'multipad-autofill-host';
    overlayHost.className = 'multipad-autofill-host multipad-autofill-dropdown';
    overlayHost.style.cssText =
      'position: fixed; top: 0; left: 0; width: 0; height: 0; z-index: 2147483647;';

    const shadowRoot = overlayHost.attachShadow({ mode: 'closed' });

    autofillDropdownEl = document.createElement('div');
    autofillDropdownEl.className = 'multipad-autofill-dropdown-inner';
    autofillDropdownEl.style.cssText = `
      position: fixed;
      z-index: 2147483647;
      background: #1E293B;
      color: #F8FAFC;
      border: 1px solid #334155;
      border-radius: 8px;
      box-shadow: 0 8px 24px rgba(0,0,0,0.5);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      font-size: 13px;
      min-width: 240px;
      max-width: 320px;
      overflow: hidden;
    `;

    const header = document.createElement('div');
    header.style.cssText =
      'padding: 8px 12px; background: #0F172A; font-weight: 600; font-size: 11px; color: #818CF8; border-bottom: 1px solid #334155; display: flex; align-items: center; justify-content: space-between;';
    header.innerHTML = '<span>🛡️ MultiPad Logins</span><span class="multipad-count" style="font-size: 10px; color: #94A3B8;"></span>';
    const countSpan = header.querySelector('.multipad-count');
    if (countSpan) countSpan.textContent = `${matchedCredentials.length} found`;
    autofillDropdownEl.appendChild(header);

    const credentialItems = [];

    matchedCredentials.forEach((cred, index) => {
      const item = document.createElement('div');
      item.style.cssText =
        'padding: 8px 12px; cursor: pointer; border-bottom: 1px solid #334155; transition: background 0.15s;';
      item.onmouseover = () => {
        selectedDropdownIndex = index;
        highlightSelectedItem(credentialItems);
      };

      const titleRow = document.createElement('div');
      titleRow.style.cssText =
        'display: flex; align-items: center; justify-content: space-between;';

      const title = document.createElement('div');
      title.style.cssText =
        'font-weight: 600; color: #F8FAFC; font-size: 12px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;';
      title.innerText = cred.title || 'Credential';
      titleRow.appendChild(title);

      if (cred.totp) {
        const totpChip = document.createElement('span');
        totpChip.style.cssText =
          'font-family: monospace; font-size: 10px; font-weight: 700; color: #10B981; background: rgba(16, 185, 129, 0.15); padding: 1px 4px; border-radius: 4px;';
        totpChip.innerText = '2FA';
        titleRow.appendChild(totpChip);
      }

      const user = document.createElement('div');
      user.style.cssText =
        'font-size: 11px; color: #94A3B8; margin-top: 2px; font-family: monospace; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;';
      user.innerText = cred.username || '(No username)';

      item.appendChild(titleRow);
      item.appendChild(user);

      item.addEventListener('mousedown', (e) => {
        if (!e || e.isTrusted !== true) return;
        e.preventDefault();
        applyAutofill(fieldSet, cred);
      });

      autofillDropdownEl.appendChild(item);
      credentialItems.push(item);
    });

    overlayHost._credentialItems = credentialItems;
    shadowRoot.appendChild(autofillDropdownEl);
    document.body.appendChild(overlayHost);

    updateDropdownPosition();

    // Attach tracking listeners
    window.addEventListener('scroll', schedulePositionUpdate, { capture: true, passive: true });
    window.addEventListener('resize', schedulePositionUpdate, { passive: true });
    targetInput.addEventListener('keydown', handleInputKeydown);
  }

  function hideSuggestions() {
    if (rafPositionId) {
      cancelAnimationFrame(rafPositionId);
      rafPositionId = null;
    }
    if (activeTargetInput) {
      activeTargetInput.removeEventListener('keydown', handleInputKeydown);
      activeTargetInput = null;
    }
    activeFieldSet = null;
    selectedDropdownIndex = -1;

    window.removeEventListener('scroll', schedulePositionUpdate, { capture: true });
    window.removeEventListener('resize', schedulePositionUpdate);

    if (overlayHost && overlayHost.parentNode) {
      overlayHost.parentNode.removeChild(overlayHost);
      overlayHost = null;
      autofillDropdownEl = null;
    }
  }

  function fetchCredentials(onSuccess) {
    if (typeof chrome === 'undefined' || !chrome.runtime || !chrome.runtime.sendMessage) {
      return;
    }
    chrome.runtime.sendMessage(
      { action: 'QUERY_CREDENTIALS', url: window.location.href },
      (response) => {
        if (chrome.runtime.lastError || !response || !response.success) {
          return;
        }
        lastFetchedAt = Date.now();
        matchedCredentials = response.matches || [];
        if (onSuccess) {
          onSuccess(matchedCredentials);
        }
      }
    );
  }

  function openOrRefreshSuggestions(input, fieldSet) {
    const isStale =
      matchedCredentials.length === 0 || Date.now() - lastFetchedAt > 10000;
    if (matchedCredentials.length > 0) {
      showSuggestions(input, fieldSet);
      if (isStale) {
        fetchCredentials((creds) => {
          if (creds && creds.length > 0 && activeTargetInput === input && overlayHost) {
            showSuggestions(input, fieldSet);
          }
        });
      }
    } else {
      fetchCredentials((creds) => {
        if (creds && creds.length > 0) {
          showSuggestions(input, fieldSet);
        }
      });
    }
  }

  function setupFormListeners(fieldSet) {
    const { form, usernameInput, pwdInput, otpInput, primaryInput } = fieldSet;

    // Attach in-field shield badge to inputs
    if (primaryInput) attachFieldBadge(primaryInput, fieldSet);
    if (usernameInput && usernameInput !== primaryInput) attachFieldBadge(usernameInput, fieldSet);
    if (otpInput && otpInput !== primaryInput) attachFieldBadge(otpInput, fieldSet);

    const handleFocus = (input) => {
      input.addEventListener('focus', (e) => {
        const triggeredByTrustedBadge = badgeMousedownFocusTarget === input;
        if (!triggeredByTrustedBadge && (!e || e.isTrusted !== true)) {
          return;
        }
        if (blurTimer) {
          clearTimeout(blurTimer);
          blurTimer = null;
        }
        if (triggeredByTrustedBadge) {
          badgeMousedownFocusHandled = true;
        }
        openOrRefreshSuggestions(input, fieldSet);
      });
      input.addEventListener('blur', () => {
        const blurredInput = input;
        if (blurTimer) clearTimeout(blurTimer);
        blurTimer = setTimeout(() => {
          blurTimer = null;
          if (activeTargetInput === blurredInput) {
            hideSuggestions();
          }
        }, 200);
      });
    };

    if (usernameInput) handleFocus(usernameInput);
    if (pwdInput) handleFocus(pwdInput);
    if (otpInput) handleFocus(otpInput);

    // Submission capture with debouncing
    let lastCaptureTime = 0;
    let lastCapturedKey = '';

    const captureSubmission = () => {
      let username = usernameInput ? usernameInput.value.trim() : '';
      if (!username && lastIdentifiedUsername) {
        username = lastIdentifiedUsername;
      }
      const password = pwdInput ? pwdInput.value : '';

      if (!password || (!username && password.length < 6)) {
        return;
      }

      const now = Date.now();
      const captureKey = `${username}:${password}:${window.location.origin}`;
      if (now - lastCaptureTime < 2000 && lastCapturedKey === captureKey) {
        return;
      }
      lastCaptureTime = now;
      lastCapturedKey = captureKey;

      chrome.runtime.sendMessage({
        action: 'CAPTURE_CREDENTIAL',
        url: window.location.origin,
        username: username,
        password: password,
      });
    };

    if (form) {
      form.addEventListener('submit', (e) => {
        if (!e || e.isTrusted !== true) return;
        captureSubmission();
      });
    }

    const submitBtns = form
      ? Array.from(
          form.querySelectorAll(
            'button[type="submit"], button:not([type]), input[type="submit"]'
          )
        )
      : [];
    for (const btn of submitBtns) {
      btn.addEventListener('click', (e) => {
        if (!e || e.isTrusted !== true) return;
        setTimeout(captureSubmission, 50);
      });
    }

    const handleKeyDown = (e) => {
      if (!e || e.isTrusted !== true) return;
      if (e.key === 'Enter' || e.keyCode === 13) {
        // If suggestion dropdown is open, dropdown key handler controls Enter
        if (overlayHost && selectedDropdownIndex >= 0) {
          return;
        }
        captureSubmission();
      }
    };
    if (pwdInput) pwdInput.addEventListener('keydown', handleKeyDown);
    if (usernameInput) usernameInput.addEventListener('keydown', handleKeyDown);
  }

  async function init() {
    fetchCredentials();

    const fieldSets = findFormFields();
    for (const fieldSet of fieldSets) {
      setupFormListeners(fieldSet);
    }
  }

  function isMultiPadNode(node) {
    if (!node || node.nodeType !== 1) return false;
    return (
      node.id === 'multipad-autofill-host' ||
      node.id === 'multipad-toast-host' ||
      (node.classList && node.classList.contains('multipad-field-badge-host'))
    );
  }

  function isSelfMutationOnly(mutations) {
    if (!Array.isArray(mutations) || mutations.length === 0) return false;
    for (let i = 0; i < mutations.length; i++) {
      const m = mutations[i];
      if (isMultiPadNode(m.target)) continue;
      let allOurs = true;
      if (m.addedNodes) {
        for (let j = 0; j < m.addedNodes.length; j++) {
          if (!isMultiPadNode(m.addedNodes[j])) {
            allOurs = false;
            break;
          }
        }
      }
      if (allOurs && m.removedNodes) {
        for (let j = 0; j < m.removedNodes.length; j++) {
          if (!isMultiPadNode(m.removedNodes[j])) {
            allOurs = false;
            break;
          }
        }
      }
      if (!allOurs) return false;
    }
    return true;
  }

  // Handle messages from extension popup
  if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.onMessage) {
    chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
      if (msg.action === 'AUTOFILL_CREDENTIAL' && msg.credential) {
        const fieldSets = findFormFields({ includeTracked: true });
        if (fieldSets.length > 0) {
          applyAutofill(fieldSets[0], msg.credential);
          sendResponse({ success: true });
        } else {
          sendResponse({ success: false, error: 'No login fields found on page' });
        }
      } else if (msg.action === 'FILL_GENERATED_PASSWORD' && msg.password) {
        const active = getDeepActiveElement(document);
        const isActivePassword =
          active &&
          active.tagName === 'INPUT' &&
          String(active.type || '').toLowerCase() === 'password' &&
          !active.disabled &&
          !active.readOnly &&
          isVisible(active);
        if (isActivePassword) {
          injectFieldValue(active, msg.password);
          sendResponse({ success: true });
        } else {
          const passwordInputs = findPasswordInputs(document);
          if (passwordInputs.length > 0) {
            injectFieldValue(passwordInputs[0], msg.password);
            sendResponse({ success: true });
          } else {
            // Never write generated passwords into username/email/search fields
            sendResponse({
              success: false,
              error: 'No password input field found on page',
            });
          }
        }
      }
      return true;
    });
  }

  if (typeof document !== 'undefined' && typeof window !== 'undefined') {
    // Run on page load
    init();
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', init);
    }

    // Observe dynamically loaded SPAs (microtask-fast, skipping self-mutations)
    if (typeof MutationObserver !== 'undefined') {
      const observer = new MutationObserver((mutations) => {
        if (isSelfMutationOnly(mutations)) return;
        pruneDisconnectedBadges();
        const fieldSets = findFormFields();
        if (fieldSets.length > 0) {
          for (const fieldSet of fieldSets) {
            setupFormListeners(fieldSet);
          }
          if (matchedCredentials.length === 0) {
            fetchCredentials();
          }
        }
      });

      if (document.body) {
        observer.observe(document.body, { childList: true, subtree: true });
      } else {
        document.addEventListener('DOMContentLoaded', () => {
          if (document.body) {
            observer.observe(document.body, { childList: true, subtree: true });
          }
        });
      }
    }
  }

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = {
      isVisible,
      collectInputsAcrossShadowDom,
      findPasswordInputs,
      findOtpInputs,
      findIdentityInputs,
      findFormFields,
      injectFieldValue,
      applyAutofill,
      showTotpToast,
      pruneDisconnectedBadges,
      isSelfMutationOnly,
      getBadgeCount: () => badgeRegistry.length,
    };
  }
})();
