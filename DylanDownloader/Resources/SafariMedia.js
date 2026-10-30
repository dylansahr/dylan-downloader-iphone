/* Shared page snapshot for Dylan Downloader and its Safari Action extension.
 * Runs only when Find media or the Safari action is invoked. It reads metadata
 * and DOM media attributes; it does not read cookies, form values or page bodies,
 * send requests, inspect resource timing, or evaluate website-provided code.
 */
var ExtensionPreprocessingJS = new (function () {
  'use strict';
  const xHosts = ['x.com', 'www.x.com', 'mobile.x.com', 'twitter.com', 'www.twitter.com', 'mobile.twitter.com'];
  const instagramHosts = ['instagram.com', 'www.instagram.com', 'm.instagram.com'];
  const scanX = () => {
    'use strict';
      const items = [], seen = new Set();
      let xVideoCount = 0, hasVideoSource = false;
      const snapshot = (postID, matchedPost) => ({items, postID, matchedPost, xVideoCount,
        xVideoState: hasVideoSource ? 'sourceAvailable' : xVideoCount ? 'sourcePending' : 'none'});
      const pageBase = document.baseURI || document.location.href;
      const statusID = raw => {
        if (!raw || typeof raw !== 'string' || raw.length > 8192) return null;
        try {
          const url = new URL(raw, pageBase);
          if (url.protocol !== 'https:' || url.username || url.password || url.port) return null;
          if (!['x.com', 'www.x.com', 'mobile.x.com', 'twitter.com', 'www.twitter.com', 'mobile.twitter.com'].includes(url.hostname.toLowerCase())) return null;
          const match = url.pathname.match(/^\/(?:[A-Za-z0-9_]{1,30}\/status|i\/web\/status|statuses)\/([1-9][0-9]{0,19})(?:\/(?:photo|video)\/[1-9][0-9]?)?\/?$/);
          return match ? match[1] : null;
        } catch (_) { return null; }
      };
      const postID = statusID(document.location.href);
      if (!postID) return snapshot('', false);
      const ownedBy = (node, article) => {
        for (let element = node; element && element !== article; element = element.parentElement) {
          if (element.tagName === 'ARTICLE') return false;
          if (element.getAttribute('data-testid') === 'quoteTweet') return false;
          if (element.tagName !== 'A' && element.getAttribute('role') === 'link') return false;
          if (element.tagName === 'A') {
            const linkedID = statusID(element.getAttribute('href') || '');
            if (linkedID && linkedID !== postID) return false;
          }
          if (element.parentElement === article) return true;
        }
        return false;
      };
      const articles = [];
      const explicitlyHidden = element => {
        for (let node = element; node; node = node.parentElement) {
          if (node.hidden) return true;
          const style = getComputedStyle(node);
          if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse') return true;
        }
        return false;
      };
      for (const time of Array.from(document.querySelectorAll('article time')).slice(0, 500)) {
        const link = time.closest('a[href]');
        const article = time.closest('article');
        if (!link || !article || statusID(link.getAttribute('href')) !== postID || !ownedBy(time, article)) continue;
        // Hidden duplicate render trees cannot make the visible post ambiguous.
        // A quoted/nested article never establishes ownership for the page.
        if (article.parentElement?.closest('article,[data-testid="quoteTweet"],[role="link"]') || explicitlyHidden(article)) continue;
        if (!articles.includes(article)) articles.push(article);
      }
      if (articles.length !== 1) return snapshot(postID, false);
      const article = articles[0];
      const absolute = raw => {
        if (!raw || typeof raw !== 'string' || raw.length > 8192) return '';
        try { return new URL(raw, pageBase).href; } catch (_) { return ''; }
      };
      const add = (raw, kind, poster = '') => {
        const url = absolute(raw);
        const posterURL = absolute(poster);
        const key = kind + ':' + url + ':' + posterURL;
        if ((!url && !posterURL) || seen.has(key) || items.length >= 20) return;
        seen.add(key);
        items.push({url, kind, poster: posterURL});
      };
      const sourceRank = raw => {
        try {
          const url = new URL(raw);
          if (url.protocol === 'blob:') return 1;
          if (url.protocol !== 'https:' || url.port || url.username || url.password ||
              !['video.twimg.com', 'video-s.twimg.com'].includes(url.hostname.toLowerCase())) return 0;
          if (/\.mp4$/i.test(url.pathname)) return 4;
          if (/\.m3u8$/i.test(url.pathname)) return 3;
          return /\.mpd$/i.test(url.pathname) ? 2 : 0;
        } catch (_) { return 0; }
      };
      const gifPoster = raw => {
        try {
          const url = new URL(raw);
          return url.protocol === 'https:' && !url.port && !url.username && !url.password &&
            url.hostname.toLowerCase() === 'pbs.twimg.com' &&
            /^\/tweet_video_thumb\/[A-Za-z0-9_-]{1,100}\.(?:jpg|jpeg|png|webp)$/.test(url.pathname) &&
            Array.from(url.searchParams.keys()).every(key => ['format', 'name'].includes(key));
        } catch (_) { return false; }
      };
      const ownedVideos = [];
      for (const video of Array.from(article.querySelectorAll('video')).slice(0, 200)) {
        if (!ownedBy(video, article)) continue;
        if (xVideoCount >= 20) break;
        ownedVideos.push(video);
        xVideoCount++;
        const sources = [video.currentSrc, video.getAttribute('src'),
          ...Array.from(video.querySelectorAll('source')).slice(0, 10).map(source => source.getAttribute('src'))]
          .map(absolute).filter(Boolean);
        // A blob currentSrc must not hide a usable source explicitly attached
        // to the same player. Keep the complete MP4 first, then HLS, then DASH.
        let chosen = '', rank = 0;
        for (const source of sources) {
          const nextRank = sourceRank(source);
          if (nextRank > rank) { chosen = source; rank = nextRank; }
        }
        const poster = absolute(video.getAttribute('poster') || '');
        hasVideoSource ||= rank > 0 || gifPoster(poster);
        add(chosen, 'video', poster);
      }
      // X may render its player shell before mounting a video element. An
      // observed shell is evidence of a player, not proof that no video exists.
      // Only its strict GIF thumbnail mapping can supply a source; ordinary
      // video posters and unrelated page images are never guessed as movies.
      const playerSelector = '[data-testid="videoPlayer"],[data-testid="videoComponent"]';
      for (const player of Array.from(article.querySelectorAll(playerSelector)).slice(0, 200)) {
        if (xVideoCount >= 20) break;
        if (!ownedBy(player, article) || ownedVideos.some(video => player.contains(video))) continue;
        const outerPlayer = player.parentElement?.closest(playerSelector);
        if (outerPlayer && article.contains(outerPlayer) && ownedBy(outerPlayer, article)) continue;
        xVideoCount++;
        const posters = new Set();
        for (const img of Array.from(player.querySelectorAll('img')).slice(0, 20)) {
          if (!ownedBy(img, article)) continue;
          const poster = absolute(img.currentSrc || img.getAttribute('src') || '');
          if (gifPoster(poster)) posters.add(poster);
        }
        if (posters.size === 1) {
          hasVideoSource = true;
          add('', 'video', Array.from(posters)[0]);
        }
      }
      for (const link of Array.from(article.querySelectorAll('a[href]')).slice(0, 300)) {
        const href = link.getAttribute('href') || '';
        if (statusID(href) !== postID || !/\/photo\/[1-9][0-9]?(?:[/?#]|$)/.test(href) || !ownedBy(link, article)) continue;
        for (const img of Array.from(link.querySelectorAll('img')).slice(0, 4)) {
          if (ownedBy(img, article)) add(img.currentSrc || img.getAttribute('src'), 'image');
        }
      }
      return snapshot(postID, true);
  };
  const scanGeneric = (reelOnly) => {
    'use strict';
      const items = [], seen = new Map();
      const limit = 250;
      let capped = false;
      const filePattern = /\.(mp4|m4v|mov|webm|mkv|avi|gif|png|jpe?g|webp|avif|heic|svg|mp3|m4a|aac|wav|ogg|flac|opus|pdf|zip|m3u8|mpd)(?:$|[?#])/i;
      const qualityKeys = ['width', 'height', 'frameRate', 'framerate', 'frame-rate', 'fps', 'bitrate', 'resolution', 'quality',
        'data-width', 'data-height', 'data-video-width', 'data-video-height', 'data-resolution', 'data-res', 'res',
        'data-quality', 'size', 'label', 'data-fps', 'data-frame-rate', 'data-bitrate'];
      const boundedQuality = value => {
        const result = {};
        if (!value || typeof value !== 'object') return result;
        for (const key of qualityKeys) {
          const field = value[key];
          if (typeof field === 'string' && field.length <= 200) result[key] = field;
          else if (typeof field === 'number' && Number.isFinite(field)) result[key] = field;
        }
        return result;
      };
      const nodeQuality = (node, raw, doc) => {
        const result = {};
        for (const key of qualityKeys) {
          // <video width/height> controls layout, not encoded dimensions.
          if (node.tagName === 'VIDEO' && ['width', 'height'].includes(key)) continue;
          const value = node.getAttribute(key);
          if (value && value.length <= 200) result[key] = value;
        }
        if (node.tagName === 'VIDEO' && node.currentSrc && node.videoWidth > 0 && node.videoHeight > 0) {
          try {
            if (new URL(raw, doc.baseURI).href === new URL(node.currentSrc, doc.baseURI).href) {
              result.width = node.videoWidth; result.height = node.videoHeight;
            }
          } catch (_) {}
        }
        return result;
      };
      const add = (raw, kind, title, mime, doc, quality = {}) => {
        if (!raw || typeof raw !== 'string' || raw.length > 16384) return;
        // Discard image-origin rows before inference, deduplication and the
        // result cap. A Reel cover can never stand in for the movie.
        if (reelOnly && (kind === 'image' || kind === 'audio')) return;
        let url;
        try { url = new URL(raw, doc.baseURI); } catch (_) { return; }
        if (!['https:', 'http:', 'blob:'].includes(url.protocol)) return;
        if (reelOnly) {
          const type = typeof mime === 'string' ? mime.split(';')[0].trim().toLowerCase() : '';
          const stream = url.protocol === 'blob:' || /\.(m3u8?|mpd)$/i.test(url.pathname) || /mpegurl|dash\+xml/.test(type);
          if (/^image\//.test(type) || (!stream && /^audio\//.test(type)) || ['text/html', 'application/xhtml+xml'].includes(type)) return;
          if (/\.(gif|png|jpe?g|webp|avif|heic|heif|svg|bmp|tiff?|mp3|m4a|aac|wav|ogg|flac|opus|html?)$/i.test(url.pathname)) return;
          const video = kind === 'video' || /^video\//.test(type) || /\.(mp4|m4v|mov|webm|mkv|avi|mpeg|mpg|3gp)$/i.test(url.pathname);
          if (!stream && !video) return;
        }
        const qualityFields = boundedQuality(quality);
        if (seen.has(url.href)) {
          const row = items[seen.get(url.href)];
          row.quality = Object.assign({}, qualityFields, row.quality || {});
          return;
        }
        if (items.length >= limit) { capped = true; return; }
        seen.set(url.href, items.length);
        const shortTitle = typeof title === 'string' ? title.trim().slice(0, 300) : '';
        items.push({url: url.href, kind: url.protocol === 'blob:' ? 'stream' : kind,
                    title: shortTitle, mime: typeof mime === 'string' ? mime.slice(0, 150) : '',
                    sourceURL: doc.location.href, quality: qualityFields});
      };
      const addSrcset = (text, title, mime, doc) => {
        if (!text || typeof text !== 'string' || text.length > 100000) return;
        const entries = [];
        let cursor = 0;
        while (cursor < text.length && entries.length < 100) {
          while (cursor < text.length && /[\s,]/.test(text[cursor])) cursor++;
          const start = cursor;
          while (cursor < text.length && !/\s/.test(text[cursor])) cursor++;
          let raw = text.slice(start, cursor), descriptor = '';
          if (raw.endsWith(',')) raw = raw.replace(/,+$/, '');
          else {
            const descriptorStart = cursor;
            while (cursor < text.length && text[cursor] !== ',') cursor++;
            descriptor = text.slice(descriptorStart, cursor).trim();
          }
          if (raw) entries.push({raw, descriptor});
        }
        entries.sort((a, b) => (parseFloat(b.descriptor) || 0) - (parseFloat(a.descriptor) || 0));
        for (const entry of entries) add(entry.raw, 'image', title + (entry.descriptor ? ' · ' + entry.descriptor : ''), mime, doc);
      };
      const docs = [document];
      if (!reelOnly) {
        for (let i = 0; i < docs.length && i < 10; i++) {
          for (const frame of Array.from(docs[i].querySelectorAll('iframe')).slice(0, 20)) {
            try { if (frame.contentDocument && !docs.includes(frame.contentDocument)) docs.push(frame.contentDocument); } catch (_) {}
          }
        }
      }
      for (const doc of docs.slice(0, 10)) {
        const pageTitle = doc.title || '';
        for (const node of Array.from(doc.querySelectorAll('video, audio')).slice(0, 300)) {
          const kind = node.tagName.toLowerCase() === 'audio' ? 'audio' : 'video';
          const title = node.getAttribute('title') || node.getAttribute('aria-label') || pageTitle;
          add(node.currentSrc, kind, title, node.getAttribute('type'), doc, nodeQuality(node, node.currentSrc, doc));
          add(node.getAttribute('src'), kind, title, node.getAttribute('type'), doc, nodeQuality(node, node.getAttribute('src'), doc));
          for (const source of Array.from(node.querySelectorAll('source')).slice(0, 50)) {
            add(source.getAttribute('src'), kind, title, source.getAttribute('type'), doc, nodeQuality(source, source.getAttribute('src'), doc));
          }
          if (kind === 'video') add(node.getAttribute('poster'), 'image', title + ' — poster image', 'image/*', doc);
        }
        const ogVideoType = doc.querySelector('meta[property="og:video:type"]')?.getAttribute('content') || '';
        for (const node of Array.from(doc.querySelectorAll('meta[property], meta[name]')).slice(0, 500)) {
          const key = (node.getAttribute('property') || node.getAttribute('name') || '').toLowerCase();
          if (/^(og:video(?::url|:secure_url)?|twitter:player:stream)$/.test(key) && !/html/i.test(ogVideoType)) {
            add(node.getAttribute('content'), 'video', pageTitle, ogVideoType, doc);
          } else if (/^og:audio(?::url|:secure_url)?$/.test(key)) {
            add(node.getAttribute('content'), 'audio', pageTitle, '', doc);
          } else if (/^(og:image(?::url|:secure_url)?|twitter:image(?::src)?)$/.test(key)) {
            add(node.getAttribute('content'), 'image', pageTitle, '', doc);
          }
        }
        let visited = 0;
        const walkJSON = (value, depth) => {
          if (!value || typeof value !== 'object' || depth > 10 || ++visited > 2000) return;
          if (Array.isArray(value)) { for (const child of value.slice(0, 100)) walkJSON(child, depth + 1); return; }
          const type = Array.isArray(value['@type']) ? value['@type'].join(' ') : String(value['@type'] || '');
          const kind = /VideoObject/i.test(type) ? 'video' : /AudioObject/i.test(type) ? 'audio' : /ImageObject/i.test(type) ? 'image' : 'file';
          const sources = value.contentUrl || value.contentURL;
          for (const source of (Array.isArray(sources) ? sources : [sources]).slice(0, 100)) {
            add(source, kind, value.name || pageTitle, value.encodingFormat, doc, boundedQuality(value));
          }
          if (kind === 'image') add(value.url, 'image', value.name || pageTitle, value.encodingFormat, doc);
          for (const key of Object.keys(value).slice(0, 100)) walkJSON(value[key], depth + 1);
        };
        for (const node of Array.from(doc.querySelectorAll('script[type="application/ld+json"]')).slice(0, 30)) {
          const text = node.textContent || '';
          if (text.length > 1000000) continue;
          try { walkJSON(JSON.parse(text), 0); } catch (_) {}
        }
        for (const node of Array.from(doc.querySelectorAll('a[href]')).slice(0, 3000)) {
          const raw = node.getAttribute('href') || '';
          if (node.hasAttribute('download') || filePattern.test(raw)) {
            add(raw, 'file', node.getAttribute('download') || node.getAttribute('title') || pageTitle, '', doc, nodeQuality(node, raw, doc));
          }
        }
        for (const node of Array.from(doc.querySelectorAll('link[rel]')).slice(0, 200)) {
          const rel = (node.getAttribute('rel') || '').toLowerCase().split(/\s+/);
          if (rel.includes('image_src')) add(node.getAttribute('href'), 'image', pageTitle, node.getAttribute('type'), doc);
          if (rel.includes('enclosure')) add(node.getAttribute('href'), 'file', pageTitle, node.getAttribute('type'), doc, nodeQuality(node, node.getAttribute('href'), doc));
        }
        for (const node of Array.from(doc.querySelectorAll('picture source[srcset]')).slice(0, 300)) {
          addSrcset(node.getAttribute('srcset'), pageTitle, node.getAttribute('type'), doc);
        }
        for (const node of Array.from(doc.querySelectorAll('img')).slice(0, 600)) {
          const title = node.getAttribute('alt') || node.getAttribute('title') || pageTitle;
          add(node.getAttribute('data-original'), 'image', title, '', doc);
          add(node.getAttribute('data-full'), 'image', title, '', doc);
          addSrcset(node.getAttribute('srcset') || node.getAttribute('data-srcset'), title, '', doc);
          add(node.currentSrc, 'image', title, '', doc);
          add(node.getAttribute('src'), 'image', title, '', doc);
          add(node.getAttribute('data-src'), 'image', title, '', doc);
        }
        if (filePattern.test(doc.location.href)) add(doc.location.href, 'file', pageTitle, doc.contentType, doc);
      }
      return {items, capped};
  };
  this.scan = function () {
    const pageURL = String(document.location.href || '');
    const title = String(document.title || '').trim().slice(0, 300);
    const base = {version: 1, pageURL, title, mode: 'generic', postID: '', matchedPost: false, items: [], capped: false};
    let page;
    try { page = new URL(pageURL); } catch (_) { return base; }
    if (page.protocol !== 'https:' || page.username || page.password || pageURL.length > 8192) return base;
    const host = page.hostname.toLowerCase();
    if (xHosts.includes(host)) {
      return Object.assign(base, {mode: 'xPost'}, scanX());
    }
    if (instagramHosts.includes(host) && !page.port) {
      // A sign-in page must never become a list of suggested account pictures.
      if (/^\/accounts\/login\/?$/.test(page.pathname)) return base;
      if (/^\/(?:reel|reels)\/[A-Za-z0-9_-]{1,100}\/?$/.test(page.pathname)) {
        return Object.assign(base, {mode: 'instagramReel'}, scanGeneric(true));
      }
    }
    if (['snapchat.com', 'www.snapchat.com', 'story.snapchat.com'].includes(host) && !page.port &&
        /^\/(?:spotlight|t)\/[A-Za-z0-9_-]{1,300}\/?$/.test(page.pathname)) {
      return Object.assign(base, scanGeneric(true));
    }
    return Object.assign(base, scanGeneric(false));
  };
  this.run = function (args) {
    let result;
    try { result = this.scan(); }
    catch (_) {
      result = {version: 1, pageURL: '', title: '', mode: 'generic', postID: '', matchedPost: false, items: [], capped: false};
    }
    const initial = result;
    let attempts = 0, finished = false;
    const finish = value => {
      if (finished) return;
      finished = true;
      args.completionFunction(value);
    };
    const needsSource = value => value.mode === 'xPost' &&
      (!value.matchedPost || value.xVideoState === 'sourcePending');
    const poll = () => {
      if (!needsSource(result) || attempts >= 10) { finish(result); return; }
      attempts++;
      setTimeout(() => {
        try { result = this.scan(); }
        catch (_) { finish(initial); return; }
        if (result.pageURL !== initial.pageURL) {
          // Never switch to another post while the user's share is pending.
          finish(Object.assign({}, initial, {matchedPost: false, items: [], xVideoCount: 0, xVideoState: 'none'}));
          return;
        }
        poll();
      }, 200);
    };
    poll();
  };
})();
