/* Runs at document_start in the page's MAIN world on X only. Records only
 * trusted top-level video manifest addresses passed to fetch/XHR. No request
 * headers, credentials, response bodies or page text are inspected. The Share
 * scanner independently requires the selected post's exact poster media ID.
 */
(() => {
  'use strict';
  const hosts = ['x.com', 'www.x.com', 'mobile.x.com', 'twitter.com', 'www.twitter.com', 'mobile.twitter.com'];
  if (!hosts.includes(location.hostname.toLowerCase()) || location.protocol !== 'https:') return;
  const installed = Symbol.for('app.kimiko.stream-capture.v1');
  if (window[installed]) return;
  window[installed] = true;
  const attribute = 'data-kimiko-stream-capture-v1';
  const ttl = 300000;
  let records = [], currentID = '', observing = false;
  const postID = () => {
    try {
      const url = new URL(location.href);
      if (url.protocol !== 'https:' || !hosts.includes(url.hostname.toLowerCase()) || url.port || url.username || url.password) return '';
      return url.pathname.match(/^\/(?:[A-Za-z0-9_]{1,30}\/status|i\/web\/status|statuses)\/([1-9][0-9]{0,19})(?:\/(?:photo|video)\/[1-9][0-9]?)?\/?$/)?.[1] || '';
    } catch (_) { return ''; }
  };
  const publish = () => {
    const id = postID();
    if (id !== currentID) { records = []; currentID = id; }
    records = records.filter(record => Date.now() - record.at >= 0 && Date.now() - record.at <= ttl);
    const root = document.documentElement;
    if (!root) return;
    if (!id) { root.removeAttribute(attribute); return; }
    const payload = JSON.stringify({version: 1, postID: id, state: observing ? 'observing' : 'unavailable', masters: records});
    if (root.getAttribute(attribute) !== payload) root.setAttribute(attribute, payload);
  };
  const record = input => {
    try {
      const raw = typeof input === 'string' ? input : input instanceof URL ? input.href :
        typeof Request !== 'undefined' && input instanceof Request ? input.url : '';
      if (!raw || raw.length > 8192) return;
      const url = new URL(raw, document.baseURI || location.href);
      if (url.protocol !== 'https:' || url.port || url.username || url.password ||
          !['video.twimg.com', 'video-s.twimg.com'].includes(url.hostname.toLowerCase())) return;
      const match = url.pathname.match(/^\/(ext_tw_video|amplify_video)\/([1-9][0-9]{0,19})\/(pu\/)?pl\/[A-Za-z0-9_-]+\.m3u8$/i);
      if (!match || (match[1] === 'ext_tw_video') !== Boolean(match[3])) return;
      publish();
      if (!currentID) return;
      const exactURL = url.href;
      if (exactURL.length > 8192) return;
      records = records.filter(entry => entry.url !== exactURL);
      records.push({url: exactURL, at: Date.now()});
      records = records.slice(-20);
      publish();
    } catch (_) { /* An observation must never change playback. */ }
  };
  try {
    const original = window.fetch;
    if (typeof original === 'function') {
      window.fetch = function (...args) {
        const result = Reflect.apply(original, this, args);
        record(args[0]);
        return result;
      };
      observing = true;
    }
  } catch (_) {}
  try {
    const original = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (...args) {
      const result = Reflect.apply(original, this, args);
      record(args[1]);
      return result;
    };
    observing = true;
  } catch (_) {}
  publish();
  document.addEventListener('DOMContentLoaded', publish, {once: true});
  window.addEventListener('popstate', publish);
  window.addEventListener('pageshow', publish);
  window.addEventListener('pagehide', () => {
    records = [];
    document.documentElement?.removeAttribute(attribute);
  });
  // Prune expired addresses and clear SPA navigation without reading page text.
  setInterval(publish, 30000);
})();
