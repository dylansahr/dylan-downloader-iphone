import Foundation

/// Shared by the app's visible browser and the Share-screen browser. Evaluate
/// pixivScanScript with WKWebView.callAsyncJavaScript in .defaultClient after
/// checking the displayed artwork identity. Arguments: artworkID, expectedURL,
/// scanToken (UUID text), maximumBytes. It returns version/pageURL/state and,
/// only on ready, a media-only pixiv envelope for native validation. Callers
/// must recheck navigation identity before accepting the asynchronous result.
enum ArtworkPageScanner {
    /// Inspect only element presence/visibility and the page title, never form
    /// values or document text. A visible challenge must be completed by the user.
    static let pageGuardScript = #"""
    (() => {
      const visible = element => element && element.getClientRects().length > 0
        && getComputedStyle(element).visibility !== 'hidden' && getComputedStyle(element).display !== 'none';
      if (Array.from(document.querySelectorAll('input[type="password"]')).some(visible)) return 'signIn';
      const challenge = '#challenge-running,#challenge-form,[data-cf-challenge],iframe[src*="captcha"],iframe[src*="challenge"],[id*="captcha"]';
      if (Array.from(document.querySelectorAll(challenge)).some(visible)
          || /just a moment|attention required|verify you are human|captcha/i.test(document.title.slice(0, 300))) return 'challenge';
      return 'ready';
    })()
    """#

    /// An explicit Find media action makes at most two same-origin requests to
    /// Pixiv's own artwork endpoints. No cookie/token is extracted; credentials
    /// stay in WebKit. The native boundary receives only media-related fields.
    static var pixivScanScript: String {
        #"""
        const pageURL = location.href;
        const answer = state => ({version:1,pageURL:pageURL,state:state});
        if (pageURL !== expectedURL || location.protocol !== 'https:' || !/^[1-9][0-9]*$/.test(artworkID)) return answer('pageChanged');
        const pageState =
        """# + pageGuardScript + #"""
        ;
        if (pageState !== 'ready') return answer(pageState);
        const key = Symbol.for('app.kimiko.artwork-scan.v1');
        const abort = new AbortController();
        if (globalThis[key]) globalThis[key].abort.abort();
        globalThis[key] = {token:scanToken,abort:abort};
        const timeout = setTimeout(() => abort.abort(), 15000);
        let remaining = Math.min(maximumBytes, 2097152);
        const fail = state => { throw {state:state}; };
        const pick = (object, fields) => {
          const output = {};
          for (const field of fields) if (object && Object.prototype.hasOwnProperty.call(object, field)) {
            const value = object[field];
            if ((typeof value !== 'string' && typeof value !== 'number') || (typeof value === 'string' && new TextEncoder().encode(value).length > 8192)) fail('unavailable');
            output[field] = value;
          }
          return output;
        };
        const read = async suffix => {
          if (location.href !== expectedURL) fail('pageChanged');
          const url = new URL('/ajax/illust/' + artworkID + suffix, location.origin);
          const response = await fetch(url.href, {method:'GET',credentials:'same-origin',redirect:'error',cache:'no-store',
            headers:{Accept:'application/json'},signal:abort.signal});
          if (response.status === 401 || response.status === 403) fail('signIn');
          if (response.status === 429) fail('rateLimited');
          if (!response.ok || response.url !== url.href || !/application\/json/i.test(response.headers.get('content-type') || '')) fail('unavailable');
          const length = Number(response.headers.get('content-length'));
          if (Number.isFinite(length) && length > remaining) fail('tooLarge');
          if (!response.body || !response.body.getReader) fail('unavailable');
          const reader = response.body.getReader(), decoder = new TextDecoder('utf-8', {fatal:true});
          let text = '';
          try {
            while (true) {
              const next = await reader.read();
              if (next.done) break;
              remaining -= next.value.byteLength;
              if (remaining < 0) { await reader.cancel(); fail('tooLarge'); }
              text += decoder.decode(next.value, {stream:true});
            }
            text += decoder.decode();
          } finally { reader.releaseLock(); }
          const value = JSON.parse(text);
          if (value && value.error === true) {
            const reason = typeof value.message === 'string' ? value.message.slice(0, 500).toLowerCase() : '';
            if (/login|log in|sign in|authentication|permission|access denied|not authorized|ログイン|権限/.test(reason)) fail('signIn');
          }
          if (!value || value.error !== false || !value.body) fail('unavailable');
          return value.body;
        };
        try {
          const body = await read('');
          if (String(body.id ?? body.illustId) !== artworkID || ![0,1,2].includes(body.illustType)
              || !Number.isInteger(body.pageCount) || body.pageCount < 1 || body.pageCount > 150) fail('unavailable');
          const metadata = pick(body, ['id','illustId','title','illustTitle','illustType','pageCount','width','height']);
          metadata.urls = pick(body.urls, ['original','regular','small']);
          const snapshot = {artworkID:artworkID,metadata:{error:false,body:metadata}};
          if (body.illustType === 2) {
            const animation = await read('/ugoira_meta');
            if (!Array.isArray(animation.frames) || animation.frames.length > 1000) fail('tooLarge');
            const media = pick(animation, ['originalSrc','src','mime_type']);
            media.frames = animation.frames.map(frame => pick(frame, ['file','delay']));
            snapshot.ugoira = {error:false,body:media};
          } else if (body.pageCount > 1) {
            const pages = await read('/pages');
            if (!Array.isArray(pages) || pages.length !== body.pageCount || pages.length > 150) fail('unavailable');
            snapshot.pages = {error:false,body:pages.map(page => ({...pick(page,['width','height']),urls:pick(page.urls,['original','regular'])}))};
          }
          if (location.href !== expectedURL || abort.signal.aborted) fail('pageChanged');
          return {version:1,pageURL:pageURL,state:'ready',pixiv:snapshot};
        } catch (error) {
          return answer(abort.signal.aborted ? 'timedOut' : error && error.state || 'unavailable');
        } finally {
          clearTimeout(timeout);
          if (globalThis[key] && globalThis[key].token === scanToken) delete globalThis[key];
        }
        """#
    }
}
