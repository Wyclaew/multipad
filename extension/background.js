// MultiPad Background Service Worker (Manifest V3)

const DEFAULT_BRIDGE_URL = 'http://127.0.0.1:48292';
const BRIDGE_FETCH_TIMEOUT_MS = 4000;
let autoPairInFlight = null;

async function fetchWithTimeout(url, options = {}, timeoutMs = BRIDGE_FETCH_TIMEOUT_MS) {
  if (typeof AbortController === 'undefined') {
    return fetch(url, options);
  }
  const controller = new AbortController();
  const timerId = setTimeout(() => {
    try {
      controller.abort();
    } catch (_) {}
  }, timeoutMs);
  try {
    return await fetch(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(timerId);
  }
}

async function getStoredConfig() {
  let pairingToken = '';
  let bridgeUrl = DEFAULT_BRIDGE_URL;

  // Prefer in-memory session storage for sensitive pairing token when available
  if (typeof chrome !== 'undefined' && chrome.storage && chrome.storage.session) {
    try {
      const sData = await chrome.storage.session.get(['pairingToken', 'bridgeUrl']);
      if (sData && sData.pairingToken) pairingToken = sData.pairingToken;
      if (sData && sData.bridgeUrl) bridgeUrl = sData.bridgeUrl;
    } catch (_) {}
  }

  // Fallback to local storage for missing token or bridgeUrl
  if (
    (!pairingToken || bridgeUrl === DEFAULT_BRIDGE_URL) &&
    typeof chrome !== 'undefined' &&
    chrome.storage &&
    chrome.storage.local
  ) {
    try {
      const lData = await chrome.storage.local.get(['pairingToken', 'bridgeUrl']);
      if (!pairingToken && lData && lData.pairingToken) pairingToken = lData.pairingToken;
      if (bridgeUrl === DEFAULT_BRIDGE_URL && lData && lData.bridgeUrl) {
        bridgeUrl = lData.bridgeUrl;
      }
    } catch (_) {}
  }

  return {
    pairingToken,
    bridgeUrl,
  };
}

async function setStoredToken(token) {
  if (typeof chrome !== 'undefined' && chrome.storage && chrome.storage.session) {
    try {
      await chrome.storage.session.set({ pairingToken: token });
    } catch (_) {}
  }
  if (typeof chrome !== 'undefined' && chrome.storage && chrome.storage.local) {
    try {
      await chrome.storage.local.set({ pairingToken: token });
    } catch (_) {}
  }
}

async function clearStoredToken() {
  if (typeof chrome !== 'undefined' && chrome.storage && chrome.storage.session) {
    try {
      await chrome.storage.session.remove(['pairingToken']);
    } catch (_) {}
  }
  if (typeof chrome !== 'undefined' && chrome.storage && chrome.storage.local) {
    try {
      await chrome.storage.local.remove(['pairingToken']);
    } catch (_) {}
  }
}

async function updateBadge(status, paired = true) {
  try {
    if (typeof chrome === 'undefined' || !chrome.action) return;
    if (status === 'offline') {
      await chrome.action.setBadgeText({ text: '!' });
      await chrome.action.setBadgeBackgroundColor({ color: '#6B7280' });
    } else if (!paired) {
      await chrome.action.setBadgeText({ text: '?' });
      await chrome.action.setBadgeBackgroundColor({ color: '#F59E0B' });
    } else if (status === 'unlocked') {
      await chrome.action.setBadgeText({ text: '' });
    } else if (status === 'locked') {
      await chrome.action.setBadgeText({ text: '🔒' });
      await chrome.action.setBadgeBackgroundColor({ color: '#EF4444' });
    } else {
      await chrome.action.setBadgeText({ text: '!' });
      await chrome.action.setBadgeBackgroundColor({ color: '#6B7280' });
    }
  } catch (err) {
    console.warn('MultiPad: failed to update badge', err);
  }
}

// Request helpers
async function fetchBridgeStatus() {
  const { bridgeUrl, pairingToken } = await getStoredConfig();
  const paired = Boolean(pairingToken);
  try {
    let res;
    try {
      res = await fetchWithTimeout(`${bridgeUrl}/api/v1/status`, {
        method: 'GET',
        headers: { 'Accept': 'application/json' },
      });
      if (res.status === 404) {
        res = await fetchWithTimeout(`${bridgeUrl}/status`, {
          method: 'GET',
          headers: { 'Accept': 'application/json' },
        });
      }
    } catch (primaryErr) {
      if (primaryErr && primaryErr.name === 'AbortError') {
        throw primaryErr;
      }
      res = await fetchWithTimeout(`${bridgeUrl}/status`, {
        method: 'GET',
        headers: { 'Accept': 'application/json' },
      });
    }
    if (!res.ok) {
      await updateBadge('offline', paired);
      return {
        success: false,
        bridgeReachable: false,
        paired,
        error: `Bridge error: HTTP ${res.status}`,
      };
    }
    const data = await res.json();
    await updateBadge(data.status, paired);
    return {
      success: true,
      ...data,
      paired,
      bridgeReachable: true,
      version: data.version || null,
      autoPairArmed: Boolean(data.autoPairArmed),
    };
  } catch (err) {
    await updateBadge('offline', false);
    return {
      success: false,
      bridgeReachable: false,
      paired,
      error: 'Bridge offline or unreachable',
    };
  }
}

async function pairBridge(code = '') {
  const { bridgeUrl } = await getStoredConfig();
  try {
    let res = await fetchWithTimeout(`${bridgeUrl}/api/v1/pair`, {
      method: 'POST',
      headers: {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ code: code }),
    });
    if (!res.ok && res.status === 404) {
      res = await fetchWithTimeout(`${bridgeUrl}/pair`, {
        method: 'POST',
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ code: code }),
      });
    }
    if (!res.ok) {
      const errData = await res.json().catch(() => ({}));
      return { success: false, error: errData.error || `Pairing failed: HTTP ${res.status}` };
    }
    const data = await res.json();
    if (data.token) {
      await setStoredToken(data.token);
      await fetchBridgeStatus();
      return { success: true, token: data.token };
    }
    return { success: false, error: 'No token returned by bridge' };
  } catch (err) {
    return { success: false, error: err.message };
  }
}

function isValidInstallTabUrl(rawUrl) {
  if (!rawUrl || typeof rawUrl !== 'string') return false;
  try {
    const parsed = new URL(rawUrl);
    return (
      parsed.protocol === 'http:' &&
      parsed.hostname === '127.0.0.1' &&
      parsed.port === '48292' &&
      (parsed.pathname === '/api/v1/extension/install' ||
        parsed.pathname === '/extension/install')
    );
  } catch (_) {
    return false;
  }
}

async function autoPairBridge() {
  const { bridgeUrl } = await getStoredConfig();
  try {
    let res = await fetchWithTimeout(`${bridgeUrl}/api/v1/pair/auto`, {
      method: 'POST',
      headers: {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({}),
    });
    if (!res.ok && res.status === 404) {
      res = await fetchWithTimeout(`${bridgeUrl}/pair/auto`, {
        method: 'POST',
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({}),
      });
    }
    if (!res.ok) {
      const errData = await res.json().catch(() => ({}));
      return {
        success: false,
        status: res.status,
        error: errData.error || `Auto-pairing failed: HTTP ${res.status}`,
      };
    }
    const data = await res.json();
    if (data && data.token) {
      await setStoredToken(data.token);
      await fetchBridgeStatus();
      return { success: true, token: data.token };
    }
    return { success: false, error: 'No token returned by bridge' };
  } catch (err) {
    return { success: false, error: err.message };
  }
}

async function tryAutoPairFromInstallTabs() {
  if (autoPairInFlight) {
    return autoPairInFlight;
  }

  autoPairInFlight = (async () => {
    try {
      const { pairingToken } = await getStoredConfig();
      if (pairingToken) {
        return { success: true, alreadyPaired: true };
      }

      let hasInstallTab = false;
      if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.query) {
        try {
          const tabs = await chrome.tabs.query({ url: 'http://127.0.0.1:48292/*' });
          if (Array.isArray(tabs)) {
            hasInstallTab = tabs.some((t) => t && isValidInstallTabUrl(t.url));
          }
        } catch (_) {}
      }

      const status = await fetchBridgeStatus();
      if (!status.success) {
        return { success: false, error: status.error || 'Bridge offline' };
      }

      if (status.autoPairArmed === true || hasInstallTab) {
        return await autoPairBridge();
      }

      return { success: false, error: 'Auto-pairing is not armed' };
    } finally {
      autoPairInFlight = null;
    }
  })();

  return autoPairInFlight;
}

async function queryCredentials(url) {
  const { bridgeUrl, pairingToken } = await getStoredConfig();
  if (!pairingToken) {
    return {
      success: false,
      unpaired: true,
      unauthorized: true,
      error: 'Not paired with MultiPad desktop',
    };
  }

  try {
    let res = await fetchWithTimeout(`${bridgeUrl}/api/v1/query`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${pairingToken}`,
      },
      body: JSON.stringify({ url }),
    });

    if (res.status === 404) {
      res = await fetchWithTimeout(`${bridgeUrl}/query`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${pairingToken}`,
        },
        body: JSON.stringify({ url }),
      });
    }

    if (res.status === 423) {
      await updateBadge('locked', true);
      return { success: false, locked: true, error: 'Vault is locked' };
    }

    if (res.status === 401) {
      await clearStoredToken();
      await updateBadge('unpaired', false);
      return {
        success: false,
        unauthorized: true,
        error: 'Invalid or expired pairing token',
      };
    }

    if (!res.ok) {
      return { success: false, error: `Query failed with status ${res.status}` };
    }

    const data = await res.json();
    await updateBadge('unlocked', true);
    return { success: true, matches: data.matches || [] };
  } catch (err) {
    await updateBadge('offline', false);
    return { success: false, error: err.message };
  }
}

async function captureCredential(url, username, password) {
  const { bridgeUrl, pairingToken } = await getStoredConfig();
  if (!pairingToken) {
    return { success: false, unpaired: true, unauthorized: true, error: 'Not paired' };
  }

  try {
    let res = await fetchWithTimeout(`${bridgeUrl}/api/v1/capture`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${pairingToken}`,
      },
      body: JSON.stringify({ url, username, password }),
    });

    if (res.status === 404) {
      res = await fetchWithTimeout(`${bridgeUrl}/capture`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${pairingToken}`,
        },
        body: JSON.stringify({ url, username, password }),
      });
    }

    if (res.status === 423) {
      await updateBadge('locked', true);
      return { success: false, locked: true, error: 'Vault is locked' };
    }

    if (res.status === 401) {
      await clearStoredToken();
      await updateBadge('unpaired', false);
      return {
        success: false,
        unauthorized: true,
        error: 'Invalid or expired pairing token',
      };
    }

    if (!res.ok) {
      return { success: false, error: `Capture failed: ${res.status}` };
    }

    return { success: true };
  } catch (err) {
    return { success: false, error: err.message };
  }
}

function handleRuntimeMessage(message, sender, sendResponse) {
  if (
    message &&
    typeof message === 'object' &&
    (message.action === 'QUERY_CREDENTIALS' || message.action === 'CAPTURE_CREDENTIAL') &&
    sender &&
    sender.tab &&
    !sender.tab.url
  ) {
    sendResponse({
      success: false,
      error: 'Unauthorized: missing sender tab URL',
    });
    return false;
  }

  (async () => {
    if (!message || typeof message !== 'object' || typeof message.action !== 'string') {
      sendResponse({ success: false, error: 'Invalid message' });
      return;
    }

    switch (message.action) {
      case 'CHECK_STATUS':
        sendResponse(await fetchBridgeStatus());
        break;

      case 'PAIR':
        // Protect PAIR so in-page content scripts cannot trigger pairing
        if (sender && sender.tab) {
          sendResponse({
            success: false,
            error: 'Unauthorized: content scripts cannot initiate pairing',
          });
          break;
        }
        sendResponse(await pairBridge(message.code));
        break;

      case 'TRY_AUTO_PAIR':
        // Protect TRY_AUTO_PAIR so in-page content scripts cannot trigger auto-pairing
        if (sender && sender.tab) {
          sendResponse({
            success: false,
            error: 'Unauthorized: content scripts cannot initiate pairing',
          });
          break;
        }
        sendResponse(await tryAutoPairFromInstallTabs());
        break;

      case 'QUERY_CREDENTIALS': {
        // Confused deputy protection: authenticate domain via browser-verified sender.tab.url
        if (sender && sender.tab) {
          if (!sender.tab.url) {
            sendResponse({
              success: false,
              error: 'Unauthorized: missing sender tab URL',
            });
            break;
          }
          sendResponse(await queryCredentials(sender.tab.url));
        } else {
          sendResponse(await queryCredentials(message.url || ''));
        }
        break;
      }

      case 'CAPTURE_CREDENTIAL': {
        if (sender && sender.tab) {
          if (!sender.tab.url) {
            sendResponse({
              success: false,
              error: 'Unauthorized: missing sender tab URL',
            });
            break;
          }
          sendResponse(await captureCredential(sender.tab.url, message.username, message.password));
        } else {
          sendResponse(await captureCredential(message.url || '', message.username, message.password));
        }
        break;
      }

      case 'GET_CONFIG':
        // Protect GET_CONFIG so untrusted content scripts cannot extract pairing tokens
        if (sender && sender.tab) {
          sendResponse({
            error: 'Unauthorized: content scripts cannot access configuration',
          });
          break;
        }
        sendResponse(await getStoredConfig());
        break;

      default:
        sendResponse({ error: 'Unknown action' });
    }
  })();
  return true; // Keep message port open for async response
}

if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.onMessage) {
  chrome.runtime.onMessage.addListener(handleRuntimeMessage);
}

if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.onActivated) {
  chrome.tabs.onActivated.addListener(async () => {
    await fetchBridgeStatus();
  });
}

if (typeof chrome !== 'undefined' && chrome.tabs && chrome.tabs.onUpdated) {
  chrome.tabs.onUpdated.addListener((_tabId, changeInfo, tab) => {
    if (
      (changeInfo && changeInfo.url && isValidInstallTabUrl(changeInfo.url)) ||
      (tab && tab.url && isValidInstallTabUrl(tab.url) && changeInfo && changeInfo.status === 'complete')
    ) {
      tryAutoPairFromInstallTabs();
    }
  });
}

if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.onInstalled) {
  chrome.runtime.onInstalled.addListener(() => {
    tryAutoPairFromInstallTabs();
  });
}

if (typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.onStartup) {
  chrome.runtime.onStartup.addListener(() => {
    tryAutoPairFromInstallTabs();
  });
}

if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    DEFAULT_BRIDGE_URL,
    getStoredConfig,
    setStoredToken,
    clearStoredToken,
    updateBadge,
    fetchBridgeStatus,
    pairBridge,
    autoPairBridge,
    isValidInstallTabUrl,
    tryAutoPairFromInstallTabs,
    queryCredentials,
    captureCredential,
    handleRuntimeMessage,
  };
}
