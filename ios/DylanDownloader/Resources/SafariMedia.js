/* Shared page snapshot for Kimiko’s Downloader and its Safari Action extension.
 * Runs only when Find media or the Safari action is invoked. It reads metadata
 * and DOM media attributes, plus visible details from the exact X post. It does
 * not read cookies or form values, send requests or run website-provided code.
 * X scans may read already-loaded
 * resource URL names only when an exact media ID matches the selected player’s poster.
 */
var ExtensionPreprocessingJS = new (function () {
  'use strict';
  const xHosts = ['x.com', 'www.x.com', 'mobile.x.com', 'twitter.com', 'www.twitter.com', 'mobile.twitter.com'];
  const instagramHosts = ['instagram.com', 'www.instagram.com', 'm.instagram.com'];
  const rule34PostID = page => {
    if (!['rule34.xxx', 'www.rule34.xxx'].includes(page.hostname.toLowerCase()) || page.port ||
        !['/', '/index.php'].includes(page.pathname)) return null;
    const query = page.searchParams;
    const ids = query.getAll('id');
    const id = ids[0] || '';
    return ids.length === 1 && /^[1-9]/.test(id) && id.length <= 20 && !/[^0-9]/.test(id) &&
      query.getAll('page').length === 1 && query.get('page') === 'post' &&
      query.getAll('s').length === 1 && query.get('s') === 'view' ? id : null;
  };
  const scanRule34Post = (page, postID) => {
    const comments = '#comment,#comments,#comment-list,.comment,.comments';
    const owned = node => node && !node.closest(comments);
    const collect = (addresses, expectedKind) => {
      const rows = [], seen = new Set();
      for (const raw of addresses) {
        if (!raw || raw.length > 8192) continue;
        try {
          const url = new URL(raw, page.href);
          const host = url.hostname.toLowerCase();
          if (url.protocol !== 'https:' || url.username || url.password || url.port ||
              !(host === 'rule34.xxx' || host.endsWith('.rule34.xxx')) ||
              !/^\/+(images|samples)\/.+/i.test(url.pathname) || /%2f|%5c/i.test(url.pathname) ||
              !/\.(gif|jpe?g|png|webp|avif|mp4|webm)$/i.test(url.pathname)) continue;
          const kind = /\.(mp4|webm)$/i.test(url.pathname) ? 'video' : 'image';
          url.hash = '';
          if ((expectedKind && kind !== expectedKind) || seen.has(url.href)) continue;
          seen.add(url.href);
          rows.push({url: url.href});
        } catch (_) {}
      }
      return rows;
    };
    const links = Array.from(document.querySelectorAll('.link-list a[href]')).slice(0, 150);
    const originals = collect(links.filter(node => owned(node) &&
      /^original (image|video)$/i.test((node.textContent || '').trim().replace(/\s+/g, ' ')))
      .map(node => node.getAttribute('href')));
    if (originals.length) return {postID, items: originals};

    const player = document.querySelector('video#gelcomVideoPlayer,#gelcomVideoPlayer video,#gelcomVideoContainer video');
    const addresses = (node, keys) => keys.map(key => node.getAttribute(key));
    if (owned(player)) {
      const keys = ['data-original', 'data-src', 'src'];
      const sources = Array.from(player.querySelectorAll('source')).slice(0, 30);
      const videos = collect([...addresses(player, keys), ...sources.flatMap(node => addresses(node, keys)), player.currentSrc], 'video');
      if (videos.length) return {postID, items: videos.slice(0, 1)};
    }
    const image = document.querySelector('img#image');
    const photos = owned(image) ? collect([...addresses(image, ['data-original', 'data-full', 'data-gif', 'data-lazy-src', 'data-src']),
      image.currentSrc, image.getAttribute('src')], 'image') : [];
    return {postID, items: photos.slice(0, 1)};
  };
  const scanX = () => {
    'use strict';
      const items = [], seen = new Set();
      let xVideoCount = 0, hasVideoSource = false;
      const xDiscovery = {resourceAPI: 'unread', resourceEntries: 0, resourceMasters: 0,
        videoPosters: 0, containerPosters: 0, missingPosters: 0, ambiguousPosters: 0,
        captureState: 'unread', captureMasters: 0};
      const snapshot = (postID, matchedPost) => ({items, postID, matchedPost, xVideoCount, xDiscovery,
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
      const ownedBy = (node, article, ownerID = postID) => {
        for (let element = node; element && element !== article; element = element.parentElement) {
          if (element.tagName === 'ARTICLE') return false;
          if (element.getAttribute('data-testid') === 'quoteTweet') return false;
          if (element.tagName !== 'A' && element.getAttribute('role') === 'link') return false;
          if (element.tagName === 'A') {
            const linkedID = statusID(element.getAttribute('href') || '');
            if (linkedID && linkedID !== ownerID) return false;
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
      const visibleText = (node, limit) => (node?.innerText ?? node?.textContent ?? '').trim().slice(0, limit);
      const details = () => {
        const owned = selector => Array.from(article.querySelectorAll(selector)).slice(0, 60)
          .filter(node => ownedBy(node, article) && !explicitlyHidden(node));
        const times = owned('time').filter(time => statusID(time.closest('a[href]')?.getAttribute('href')) === postID);
        const timestamp = times[0];
        const postPath = new URL(absolute(timestamp?.closest('a[href]')?.getAttribute('href')) || pageBase).pathname;
        const namedHandle = postPath.match(/^\/(?!i\/)([A-Za-z0-9_]{1,30})\/status\//i)?.[1];
        const authors = owned('[data-testid="User-Name"]');
        if (authors.length !== 1) return null;
        const profileHandle = link => {
          if (!link || !ownedBy(link, article)) return '';
          try {
            const url = new URL(link.getAttribute('href'), pageBase);
            if (url.protocol !== 'https:' || url.port || url.username || url.password || !xHosts.includes(url.hostname)) return '';
            return url.pathname.match(/^\/([A-Za-z0-9_]{1,30})\/?$/)?.[1] || '';
          } catch (_) { return ''; }
        };
        const profileLinks = Array.from(authors[0].querySelectorAll('a[href]')).slice(0, 10)
          .map(link => ({handle: profileHandle(link), text: visibleText(link, 100)})).filter(link => link.handle);
        const account = profileLinks.find(link => link.text.toLowerCase() === '@' + link.handle.toLowerCase());
        if (!account || (namedHandle && namedHandle.toLowerCase() !== account.handle.toLowerCase())) return null;
        const name = profileLinks.find(link => link.handle.toLowerCase() === account.handle.toLowerCase() &&
          link.text && !link.text.startsWith('@'))?.text || account.handle;
        const avatar = owned('[data-testid="Tweet-User-Avatar"] img').find(img =>
          profileHandle(img.closest('a[href]')).toLowerCase() === account.handle.toLowerCase());
        const number = /^[0-9]{1,19}(?:[.,\u00a0\u202f ][0-9]{1,3}){0,6}[KMB]?$/i;
        const count = (node, labels) => {
          if (!node) return '';
          const aria = node.getAttribute('aria-label') || '';
          const pattern = new RegExp('^([0-9][0-9., \\u00a0\\u202f]{0,23}[KMB]?)\\s+(?:' + labels + ')\\b', 'i');
          const shown = visibleText(node, 48);
          const match = aria.match(pattern) || shown.match(pattern);
          const value = match ? match[1].trim() : shown;
          return number.test(value) ? value : '';
        };
        const analytics = owned('a[href]').find(link => {
          const path = (link.getAttribute('href') || '').split(/[?#]/, 1)[0];
          return path.endsWith('/analytics') && statusID(path.slice(0, -'/analytics'.length)) === postID;
        });
        return {
          id: postID, handle: account.handle, name,
          avatar: absolute(avatar?.currentSrc || avatar?.getAttribute('src')),
          caption: visibleText(owned('[data-testid="tweetText"]')[0], 1201),
          postedAt: timestamp?.getAttribute('datetime') || '',
          replies: count(owned('[data-testid="reply"]')[0], 'repl(?:y|ies)'),
          reposts: count(owned('[data-testid="retweet"],[data-testid="unretweet"]')[0], 'reposts?|retweets?'),
          likes: count(owned('[data-testid="like"],[data-testid="unlike"]')[0], 'likes?'),
          views: count(analytics, 'views?'),
          quote: quotedDetails()
        };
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
      const playerSelector = '[data-testid="videoPlayer"],[data-testid="videoComponent"]';
      const posterIdentity = raw => {
        try {
          const url = new URL(raw);
          if (url.protocol !== 'https:' || url.port || url.username || url.password || url.hostname.toLowerCase() !== 'pbs.twimg.com') return '';
          const match = url.pathname.match(/^\/(ext_tw_video|amplify_video)_thumb\/([1-9][0-9]{0,19})\/(?:pu\/)?img\/[A-Za-z0-9_-]+\.(?:jpg|jpeg|png|webp)$/i);
          return match ? match[1] + ':' + match[2] : (gifPoster(raw) ? 'gif:' + url.pathname : '');
        } catch (_) { return ''; }
      };
      const quotedDetails = () => {
        const containers = Array.from(article.querySelectorAll('[data-testid="quoteTweet"],[role="link"]')).slice(0, 60)
          .filter(node => !explicitlyHidden(node) && node.querySelector('[data-testid="User-Name"]') &&
            (node.parentElement === article || ownedBy(node.parentElement, article)));
        if (containers.length !== 1) return null;
        const container = containers[0];
        const box = container.matches('[data-testid="quoteTweet"]') ? container :
          container.querySelector('[data-testid="quoteTweet"]') || container;
        const links = [container, box, ...Array.from(box.querySelectorAll('a[href]')).slice(0, 60)]
          .filter(link => !explicitlyHidden(link))
          .map(link => ({url: absolute(link.getAttribute('href')), timed: Boolean(link.querySelector('time'))}))
          .map(link => ({...link, id: statusID(link.url)}))
          .filter(link => link.id && link.id !== postID);
        const timed = links.filter(link => link.timed);
        const quotes = new Map((timed.length ? timed : links).map(link => [link.id, link.url]));
        if (quotes.size !== 1) return null;
        const [id, url] = quotes.entries().next().value;
        const owned = selector => Array.from(box.querySelectorAll(selector)).slice(0, 60)
          .filter(node => ownedBy(node, box, id) && !explicitlyHidden(node));
        const authors = owned('[data-testid="User-Name"]');
        if (authors.length !== 1) return null;
        const header = visibleText(authors[0], 220);
        const shownHandle = header.match(/@([A-Za-z0-9_]{1,30})\b/g)?.at(-1)?.slice(1);
        const namedHandle = new URL(url).pathname.match(/^\/(?!i\/)([A-Za-z0-9_]{1,30})\/status\//i)?.[1];
        const handle = namedHandle || shownHandle;
        if (!handle || (shownHandle && shownHandle.toLowerCase() !== handle.toLowerCase())) return null;
        const index = header.toLowerCase().lastIndexOf('@' + handle.toLowerCase());
        const name = (index >= 0 ? header.slice(0, index) : header).trim() || handle;
        const previews = [...owned('video[poster]').map(node => absolute(node.getAttribute('poster'))),
          ...owned('img').map(node => absolute(node.currentSrc || node.getAttribute('src')))];
        const preview = previews.find(raw => posterIdentity(raw) || raw.startsWith('https://pbs.twimg.com/media/')) || '';
        return {id, handle, name, caption: visibleText(owned('[data-testid="tweetText"]')[0], 1201), preview};
      };
      // Read bounded metadata only when the selected player lacks a direct source.
      // Export counts, never unrelated resource names or numeric asset identifiers.
      let loadedMasters;
      const loadedVideos = [];
      const resourceMasters = () => {
        if (loadedMasters !== undefined) return loadedMasters;
        loadedMasters = [];
        if (typeof performance === 'undefined' || typeof performance.getEntriesByType !== 'function') {
          xDiscovery.resourceAPI = 'unavailable'; return loadedMasters;
        }
        try {
          const entries = performance.getEntriesByType('resource').slice(-500);
          xDiscovery.resourceAPI = 'available'; xDiscovery.resourceEntries = entries.length;
          for (let i = entries.length - 1; i >= 0; i--) {
            const raw = entries[i].name;
            if (typeof raw !== 'string' || raw.length > 8192) continue;
            let url; try { url = new URL(raw); } catch (_) { continue; }
            if (url.protocol !== 'https:' || url.port || url.username || url.password ||
                !['video.twimg.com', 'video-s.twimg.com'].includes(url.hostname.toLowerCase())) continue;
            const match = url.pathname.match(/^\/(ext_tw_video|amplify_video)\/([1-9][0-9]{0,19})\/(pu\/)?pl\/[A-Za-z0-9_-]+\.m3u8$/i);
            if (match && (match[1] === 'ext_tw_video') === Boolean(match[3])) {
              loadedMasters.push({key: match[1] + ':' + match[2], url: raw});
              continue;
            }
            const video = url.pathname.match(/^\/(ext_tw_video|amplify_video)\/([1-9][0-9]{0,19})\/(pu\/)?vid\/(?:avc1\/)?([1-9][0-9]{0,4})x([1-9][0-9]{0,4})\/([A-Za-z0-9_-]{1,100})\.mp4$/i);
            const status = entries[i].responseStatus;
            if (!video || (video[1] === 'ext_tw_video') !== Boolean(video[3]) || url.href !== raw || url.hash ||
                (status && status !== 200) || /^(?:init|segment|chunk|fragment|audio)(?:$|[_-]|[0-9])/i.test(video[6]) ||
                Array.from(url.searchParams.keys()).some(key => /^(?:range|bytes?|start|end|offset|length|segment|chunk)$/i.test(key))) continue;
            loadedVideos.push({key: video[1] + ':' + video[2], url: raw, area: Number(video[4]) * Number(video[5])});
          }
          xDiscovery.resourceMasters = loadedMasters.length;
          loadedVideos.sort((first, second) => second.area - first.area);
        } catch (_) { xDiscovery.resourceAPI = 'failed'; loadedMasters = []; loadedVideos.length = 0; xDiscovery.resourceMasters = 0; }
        return loadedMasters;
      };
      let capturedMasters;
      const captureMasters = () => {
        if (capturedMasters !== undefined) return capturedMasters;
        capturedMasters = [];
        const raw = document.documentElement?.getAttribute('data-kimiko-stream-capture-v1');
        if (!raw) { xDiscovery.captureState = 'notInstalled'; return capturedMasters; }
        xDiscovery.captureState = 'invalid';
        if (raw.length > 180000) return capturedMasters;
        try {
          const payload = JSON.parse(raw);
          if (!payload || typeof payload !== 'object' || Array.isArray(payload) ||
              Object.keys(payload).sort().join(',') !== 'masters,postID,state,version' ||
              payload.version !== 1 || !['observing', 'unavailable'].includes(payload.state) ||
              !Array.isArray(payload.masters) || payload.masters.length > 20) return capturedMasters;
          if (payload.postID !== postID) { xDiscovery.captureState = 'otherPost'; return capturedMasters; }
          xDiscovery.captureState = payload.state;
          const now = Date.now();
          let expired = false;
          for (const entry of payload.masters) {
            if (!entry || typeof entry !== 'object' || Array.isArray(entry) ||
                Object.keys(entry).sort().join(',') !== 'at,url' ||
                typeof entry.url !== 'string' || entry.url.length > 8192 ||
                !Number.isSafeInteger(entry.at) || entry.at > now + 1000) continue;
            if (now - entry.at > 300000) { expired = true; continue; }
            let url; try { url = new URL(entry.url); } catch (_) { continue; }
            if (url.href !== entry.url || url.protocol !== 'https:' || url.port || url.username || url.password ||
                !['video.twimg.com', 'video-s.twimg.com'].includes(url.hostname.toLowerCase())) continue;
            const match = url.pathname.match(/^\/(ext_tw_video|amplify_video)\/([1-9][0-9]{0,19})\/(pu\/)?pl\/[A-Za-z0-9_-]+\.m3u8$/i);
            if (!match || (match[1] === 'ext_tw_video') !== Boolean(match[3]) || payload.state !== 'observing') continue;
            if (!capturedMasters.some(value => value.url === entry.url)) capturedMasters.push({key: match[1] + ':' + match[2], url: entry.url});
          }
          xDiscovery.captureMasters = capturedMasters.length;
          if (capturedMasters.length) xDiscovery.captureState = 'captured';
          else if (expired) xDiscovery.captureState = 'expired';
        } catch (_) { capturedMasters = []; xDiscovery.captureMasters = 0; }
        return capturedMasters;
      };
      const loadedSourceForPoster = poster => {
        const key = posterIdentity(poster);
        if (!key || key.startsWith('gif:')) return '';
        const masters = resourceMasters();
        return loadedVideos.find(entry => entry.key === key)?.url || masters.find(entry => entry.key === key)?.url ||
          captureMasters().find(entry => entry.key === key)?.url || '';
      };
      const containerPoster = container => {
        const posters = new Map();
        for (const img of Array.from(container.querySelectorAll('img')).slice(0, 20)) {
          if (!ownedBy(img, article)) continue;
          const raw = absolute(img.currentSrc || img.getAttribute('src') || '');
          const key = posterIdentity(raw);
          if (key) posters.set(key, raw);
        }
        if (posters.size === 1) { xDiscovery.containerPosters++; return posters.values().next().value; }
        if (posters.size > 1) xDiscovery.ambiguousPosters++;
        else xDiscovery.missingPosters++;
        return '';
      };
      const posterForVideo = video => {
        const direct = absolute(video.getAttribute('poster') || '');
        if (posterIdentity(direct)) { xDiscovery.videoPosters++; return direct; }
        let container;
        for (let node = video.parentElement; node && node !== article; node = node.parentElement) {
          if (!node.matches(playerSelector) || !ownedBy(node, article)) continue;
          const videos = Array.from(node.querySelectorAll('video')).slice(0, 200).filter(value => ownedBy(value, article));
          if (videos.length === 1 && videos[0] === video) container = node;
        }
        if (container) return containerPoster(container);
        xDiscovery.missingPosters++;
        return direct;
      };
      const ownedVideos = [];
      for (const video of Array.from(article.querySelectorAll('video')).slice(0, 200)) {
        if (!ownedBy(video, article)) continue;
        if (xVideoCount >= 20) break;
        ownedVideos.push(video);
        xVideoCount++;
        const poster = posterForVideo(video);
        const sources = [video.currentSrc, video.getAttribute('src'),
          ...Array.from(video.querySelectorAll('source')).slice(0, 10).map(source => source.getAttribute('src'))]
          .map(absolute).filter(Boolean);
        if (!sources.some(source => sourceRank(source) >= 3)) {
          if (!gifPoster(poster)) resourceMasters();
          const loaded = loadedSourceForPoster(poster);
          if (loaded) sources.push(loaded);
        }
        // A blob currentSrc must not hide a usable source explicitly attached
        // to the same player. Keep the complete MP4 first, then HLS, then DASH.
        let chosen = '', rank = 0;
        for (const source of sources) {
          const nextRank = sourceRank(source);
          if (nextRank > rank) { chosen = source; rank = nextRank; }
        }
        hasVideoSource ||= rank >= 3 || gifPoster(poster);
        add(chosen, 'video', poster);
      }
      // X may render its player shell before mounting a video element. An
      // observed shell is evidence of a player, not proof that no video exists.
      // A source requires a poster match to an observed address or the strict GIF mapping.
      for (const player of Array.from(article.querySelectorAll(playerSelector)).slice(0, 200)) {
        if (xVideoCount >= 20) break;
        if (!ownedBy(player, article) || ownedVideos.some(video => player.contains(video))) continue;
        const outer = player.parentElement?.closest(playerSelector);
        if (outer && article.contains(outer) && ownedBy(outer, article)) continue;
        xVideoCount++;
        const poster = containerPoster(player);
        if (gifPoster(poster)) { hasVideoSource = true; add('', 'video', poster); }
        else {
          resourceMasters();
          const source = loadedSourceForPoster(poster);
          if (source) { hasVideoSource = true; add(source, 'video', poster); }
        }
      }
      for (const link of Array.from(article.querySelectorAll('a[href]')).slice(0, 300)) {
        const href = link.getAttribute('href') || '';
        if (statusID(href) !== postID || !/\/photo\/[1-9][0-9]?(?:[/?#]|$)/.test(href) || !ownedBy(link, article)) continue;
        for (const img of Array.from(link.querySelectorAll('img')).slice(0, 4)) {
          if (ownedBy(img, article)) add(img.currentSrc || img.getAttribute('src'), 'image');
        }
      }
      const result = snapshot(postID, true);
      const postDetails = items.length ? details() : null;
      if (postDetails) result.xPostDetails = postDetails;
      return result;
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
      const add = (raw, kind, title, mime, doc, quality = {}, poster = '', assetGroup = '') => {
        if (!raw || typeof raw !== 'string' || raw.length > 16384) return;
        // Discard image-origin rows before inference, deduplication and the
        // result cap. A Reel cover can never stand in for the movie.
        if (reelOnly && (kind === 'image' || kind === 'audio')) return;
        let url;
        try { url = new URL(raw, doc.baseURI); } catch (_) { return; }
        if (!['https:', 'http:', 'blob:'].includes(url.protocol)) return;
        if (url.protocol !== 'blob:') url.hash = '';
        if (/^(?:(?:(?:ajax|image|img|video)[-_])?(?:loading|loader|spinner|preloader|placeholder)(?:[-_]?(?:[0-9]+|small|large|dark|light|white|black))?|(?:1x1|spacer|blank|transparent|pixel|tracking[-_]pixel))\.gif$/i.test(url.pathname.split('/').pop())) return;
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
          if (!row.poster && poster) row.poster = poster;
          if (!row.assetGroup && assetGroup) row.assetGroup = assetGroup;
          return;
        }
        if (items.length >= limit) { capped = true; return; }
        seen.set(url.href, items.length);
        const shortTitle = typeof title === 'string' ? title.trim().slice(0, 300) : '';
        items.push({url: url.href, kind: url.protocol === 'blob:' ? 'stream' : kind,
                    title: shortTitle, mime: typeof mime === 'string' ? mime.slice(0, 150) : '',
                    sourceURL: doc.location.href, quality: qualityFields, poster, assetGroup});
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
        let playerNumber = 0;
        const pageTitle = doc.title || '';
        const absolute = raw => {
          if (!raw || typeof raw !== 'string' || raw.length > 8192) return '';
          try { return new URL(raw, doc.baseURI).href; } catch (_) { return ''; }
        };
        const ogPoster = absolute(doc.querySelector('meta[property="og:image:secure_url"],meta[property="og:image"],meta[name="twitter:image"]')?.getAttribute('content'));
        if (doc === document && /^(?:www\.|m\.)?xvideos\.com$/i.test(doc.location.hostname) &&
            /^\/video\.?[a-z0-9]{1,40}(?:\/[^/]{0,400})?\/?$/i.test(doc.location.pathname)) {
          const fields = new Map();
          for (const script of Array.from(doc.querySelectorAll('script:not([src])')).slice(0, 80)) {
            const body = script.textContent || '';
            if (body.length > 524288) continue;
            const calls = /\bhtml5player\s*\.\s*(setVideoUrlHigh|setVideoUrlLow|setVideoHLS|setThumbUrl)\s*\(\s*(?:"((?:[^"\\\r\n]|\\.)*)"|'((?:[^'\\\r\n]|\\.)*)')\s*\)/g;
            let call, remaining = 32;
            while (remaining-- > 0 && (call = calls.exec(body))) {
              const value = (call[2] || call[3] || '').replace(/\\\//g, '/').replace(/\\u0026/gi, '&');
              try {
                if (!value || value.includes('\\')) continue;
                const url = new URL(absolute(value));
                if (url.protocol !== 'https:' || url.username || url.password || url.port ||
                    !/(^|\.)xvideos-cdn\.com$/i.test(url.hostname)) continue;
                if (fields.has(call[1]) && fields.get(call[1]) !== url.href) fields.set(call[1], '');
                else fields.set(call[1], url.href);
              } catch (_) {}
            }
          }
          const poster = fields.get('setThumbUrl') || ogPoster;
          for (const key of ['setVideoUrlHigh', 'setVideoUrlLow', 'setVideoHLS']) {
            const source = fields.get(key);
            if (source && (key === 'setVideoHLS' ? /\.m3u8$/i : /\.mp4$/i).test(new URL(source).pathname)) {
              add(source, 'video', pageTitle, '', doc, {}, poster);
            }
          }
        }
        for (const node of Array.from(doc.querySelectorAll('video, audio')).slice(0, 300)) {
          const group = String(docs.indexOf(doc)) + ':' + String(playerNumber++);
          const preview = absolute(node.getAttribute('poster'));
          const kind = node.tagName.toLowerCase() === 'audio' ? 'audio' : 'video';
          const title = node.getAttribute('title') || node.getAttribute('aria-label') || pageTitle;
          add(node.currentSrc, kind, title, node.getAttribute('type'), doc, nodeQuality(node, node.currentSrc, doc), preview, group);
          add(node.getAttribute('src'), kind, title, node.getAttribute('type'), doc, nodeQuality(node, node.getAttribute('src'), doc), preview, group);
          for (const source of Array.from(node.querySelectorAll('source')).slice(0, 50)) {
            add(source.getAttribute('src'), kind, title, source.getAttribute('type'), doc, nodeQuality(source, source.getAttribute('src'), doc), preview, group);
          }
          if (kind === 'video') add(node.getAttribute('poster'), 'image', title + ' — poster image', 'image/*', doc);
        }
        const ogVideoType = doc.querySelector('meta[property="og:video:type"]')?.getAttribute('content') || '';
        for (const node of Array.from(doc.querySelectorAll('meta[property], meta[name]')).slice(0, 500)) {
          const key = (node.getAttribute('property') || node.getAttribute('name') || '').toLowerCase();
          if (/^(og:video(?::url|:secure_url)?|twitter:player:stream)$/.test(key) && !/html/i.test(ogVideoType)) {
            add(node.getAttribute('content'), 'video', pageTitle, ogVideoType, doc, {}, ogPoster);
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
          const images = Array.isArray(value.thumbnailUrl) ? value.thumbnailUrl.slice(0, 8) : [value.thumbnailUrl];
          const poster = kind === 'video' ? images.map(absolute).find(Boolean) || '' : '';
          for (const source of (Array.isArray(sources) ? sources : [sources]).slice(0, 100)) {
            add(source, kind, value.name || pageTitle, value.encodingFormat, doc, boundedQuality(value), poster);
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
        for (const node of Array.from(doc.querySelectorAll('picture source[srcset],picture source[data-srcset]')).slice(0, 300)) {
          addSrcset(node.getAttribute('data-srcset') || node.getAttribute('srcset'), pageTitle, node.getAttribute('type'), doc);
        }
        for (const node of Array.from(doc.querySelectorAll('img')).slice(0, 600)) {
          const title = node.getAttribute('alt') || node.getAttribute('title') || pageTitle;
          for (const key of ['data-original', 'data-full', 'data-gif', 'data-lazy-src', 'data-src']) {
            add(node.getAttribute(key), 'image', title, '', doc);
          }
          addSrcset(node.getAttribute('data-srcset') || node.getAttribute('srcset'), title, '', doc);
          const width = node.naturalWidth || Number(node.getAttribute('width'));
          const height = node.naturalHeight || Number(node.getAttribute('height'));
          const current = absolute(node.currentSrc || node.getAttribute('src'));
          if (width > 0 && width <= 2 && height > 0 && height <= 2 && /\.gif$/i.test(current.split(/[?#]/)[0])) continue;
          add(node.currentSrc, 'image', title, '', doc);
          add(node.getAttribute('src'), 'image', title, '', doc);
        }
        if (!reelOnly) {
          for (const node of Array.from(doc.querySelectorAll('[style]')).slice(0, 500)) {
            const image = node.style.backgroundImage;
            if (!image || image.length > 8192) continue;
            const references = image.matchAll(/\burl\(\s*(?:"([^"]+)"|'([^']+)'|([^()\s]+))\s*\)/gi);
            for (const entry of references) {
              const address = absolute(entry[1] || entry[2] || entry[3]);
              if (!address) continue;
              const path = new URL(address).pathname;
              if (/\.(?:gif|png|jpe?g|webp|avif|heic|heif|bmp|tiff?|svg)$/i.test(path)) {
                add(address, 'image', pageTitle, /\.gif$/i.test(path) ? 'image/gif' : '', doc);
            }
            }
          }
        }
        if (filePattern.test(doc.location.href)) add(doc.location.href, 'file', pageTitle, doc.contentType, doc);
      }
      return {items, capped};
  };
  const instagramStoryFor = page => {
    if (page.protocol !== 'https:' || page.username || page.password || page.port ||
        !instagramHosts.includes(page.hostname.toLowerCase())) return null;
    const match = page.pathname.match(/^\/stories\/([A-Za-z0-9._]{1,30})\/([1-9][0-9]{0,19})\/?$/);
    if (!match || match[1].toLowerCase() === 'highlights') return null;
    return {username: match[1].toLowerCase(), id: match[2]};
  };
  const storyMediaID = value => {
    // JSON numbers larger than JavaScript’s safe integer range have already
    // lost precision. Instagram also provides exact string and compound IDs.
    const raw = typeof value === 'string' ? value : Number.isSafeInteger(value) ? String(value) : '';
    return raw.length <= 41 ? raw.match(/^([1-9][0-9]{0,19})(?:_[1-9][0-9]{0,19})?$/)?.[1] : undefined;
  };
  const storyMatches = (node, story) => {
    const ids = ['pk', 'id', 'media_id'].map(key => storyMediaID(node[key])).filter(Boolean);
    return ids.length > 0 && ids.every(id => id === story.id) &&
        [node.user?.username, node.owner?.username].filter(name => typeof name === 'string')
            .every(name => name.toLowerCase() === story.username);
  };
  const scanInstagramMedia = (matches, story, includeMusic = false) => {
    const nodes = [];
    let remaining = 50000, total = 0;
    const pick = node => {
      const result = {};
      for (const key of ['code', 'shortcode', 'original_width', 'original_height', 'media_type', 'is_video', 'video_url', 'display_url', 'display_uri']) {
        const value = node[key];
        if ((typeof value === 'string' && value.length <= 8192) || typeof value === 'number' || typeof value === 'boolean') result[key] = value;
      }
      if (node.dimensions && typeof node.dimensions === 'object') result.dimensions = {width: node.dimensions.width, height: node.dimensions.height};
      const versions = list => Array.isArray(list) ? list.slice(0, 100).map(v => {
        const item = {};
        for (const key of ['url', 'src', 'width', 'height', 'config_width', 'config_height']) {
          const value = v && v[key];
          if ((typeof value === 'string' && value.length <= 8192) || typeof value === 'number') item[key] = value;
        }
        return item;
      }) : [];
      if (node.image_versions2) result.image_versions2 = {candidates: versions(node.image_versions2.candidates)};
      if (node.display_resources) result.display_resources = versions(node.display_resources);
      if (node.video_versions) result.video_versions = versions(node.video_versions);
      if (story) {
        for (const key of ['pk', 'id', 'media_id']) {
          if (storyMediaID(node[key])) result[key] = String(node[key]);
        }
        for (const key of ['user', 'owner']) {
          const name = node[key]?.username;
          if (typeof name === 'string' && name.length <= 30) result[key] = {username: name};
        }
      }
      return result;
    };
    const pickMusic = source => {
      const result = {};
      const audio = value => {
        const url = value?.progressive_download_url;
        const copy = typeof url === 'string' && url.length <= 8192 ? {progressive_download_url: url} : {};
        if (typeof value?.should_mute_audio === 'boolean') copy.should_mute_audio = value.should_mute_audio;
        return copy;
      };
      if (source.music_info && typeof source.music_info === 'object') {
        const info = source.music_info;
        const timing = {};
        for (const key of ['audio_asset_start_time_in_ms', 'overlap_duration_in_ms', 'should_mute_audio']) {
          const value = info.music_consumption_info?.[key];
          if (Number.isSafeInteger(value) || typeof value === 'boolean') timing[key] = value;
        }
        result.music_info = {music_asset_info: audio(info.music_asset_info), music_consumption_info: timing};
      }
      if (source.original_sound_info && typeof source.original_sound_info === 'object') {
        result.original_sound_info = audio(source.original_sound_info);
      }
      return result;
    };
    const walk = (value, depth) => {
      if (!value || typeof value !== 'object' || remaining-- <= 0 || depth > 60 || nodes.length >= 40) return;
      if (!Array.isArray(value) && matches(value)) {
        const hasMedia = value.image_versions2 || value.display_resources || value.carousel_media ||
          value.edge_sidecar_to_children || value.video_versions || value.video_url || (story && (value.display_url || value.display_uri));
        const node = pick(value);
        if (includeMusic) {
          Object.assign(node, pickMusic(value));
          for (const key of ['music_metadata', 'clips_metadata']) {
            if (value[key] && typeof value[key] === 'object') {
              const music = pickMusic(value[key]);
              if (Object.keys(music).length) node[key] = music;
            }
          }
        }
        if (!story) {
          const children = value.carousel_media || (value.edge_sidecar_to_children?.edges || []).map(e => e.node);
          if (Array.isArray(children) && children.length) node.carousel_media = children.slice(0, 20).map(pick);
        }
        if (hasMedia || node.music_info || node.original_sound_info || node.music_metadata || node.clips_metadata) nodes.push(node);
        if (hasMedia) return;
      }
      for (const child of Object.values(value)) walk(child, depth + 1);
    };
    for (const script of Array.from(document.querySelectorAll('script[type="application/json"],script[type="application/ld+json"]')).slice(0, 60)) {
      const raw = script.textContent || '';
      total += raw.length;
      if (total > 2000000) break;
      try {
        const data = story ? JSON.parse(raw, (key, value, context) => {
          if (['pk', 'id', 'media_id'].includes(key) && typeof value === 'number' &&
              !Number.isSafeInteger(value) && storyMediaID(context?.source)) return context.source;
          return value;
        }) : JSON.parse(raw);
        walk(data, 0);
      } catch (_) {}
    }
    return {instagramMedia: nodes, items: [], capped: false};
  };
  const scanInstagramPost = (code, includeMusic) => scanInstagramMedia(node => (node.code || node.shortcode) === code, null, includeMusic);

  const scanInstagramStory = (page, story) => {
    const result = scanInstagramMedia(node => storyMatches(node, story), story);
    // Stories can advance while other players remain in the document. A
    // source without an exact Story marker or enclosing permalink is ignored.
    const sources = new Set();
    for (const video of Array.from(document.querySelectorAll('video')).slice(0, 40)) {
      const scope = video.closest('a[href],[data-story-id],[data-media-id]');
      if (!scope) continue;
      const ids = ['data-story-id', 'data-media-id'].map(name => storyMediaID(scope.getAttribute(name))).filter(Boolean);
      const href = scope.getAttribute('href') || '';
      let linked = null;
      if (href.startsWith('/') || href.startsWith('https://')) {
        try { linked = instagramStoryFor(new URL(href, page)); } catch (_) {}
      }
      if (!ids.every(id => id === story.id) || (linked && (linked.id !== story.id || linked.username !== story.username))) continue;
      if (!ids.length && !linked) continue;
      const raw = video.currentSrc || video.getAttribute('src') || '';
      if (!raw || raw.length > 8192) continue;
      try {
        const file = new URL(raw);
        if (file.protocol !== 'https:' || file.username || file.password || file.port ||
            !/\.(?:cdninstagram\.com|fbcdn\.net)$/i.test(file.hostname) ||
            !/\.(?:mp4|m4v|mov)$/i.test(file.pathname) ||
            Array.from(file.searchParams.keys()).some(key => /^(?:bytestart|byteend|range)$/i.test(key))) continue;
        sources.add(raw);
      } catch (_) {}
    }
    if (sources.size === 1) {
      result.instagramStoryPlayer = {pk: story.id, owner: {username: story.username}, media_type: 2,
        video_url: sources.values().next().value};
    }
    return result;
  };

  const scanJoyReactor = (page, postID) => {
    const items = [], seen = new Set(), roots = new Set();
    let capped = false;
    const family = host => host.toLowerCase().replace(/^www\./, '');
    const excluded = node => {
      if (!node || /^(HEAD|SCRIPT|STYLE|TEMPLATE|NOSCRIPT|IFRAME|ASIDE|NAV)$/.test(node.tagName)) return true;
      return ((node.className || '') + ' ' + (node.id || '')).toLowerCase().split(/\s+/).some(token =>
        token === 'sidebar' || token === 'related' || /^(recommend|comment|post_comment|post-comment|related[-_])/.test(token));
    };
    const identity = node => {
      for (const key of ['data-post-id', 'data-postid']) {
        const value = node.getAttribute(key) || '';
        if (/^[1-9][0-9]{0,19}$/.test(value)) return value;
      }
      const match = (node.id || '').match(/^(?:postContainer|post[-_]?)([1-9][0-9]{0,19})$/);
      return match ? match[1] : null;
    };
    const isRoot = node => node.tagName === 'ARTICLE' || identity(node) !== null ||
      ['postcontainer', 'post', 'content'].some(c => node.classList?.contains(c) ||
        String(node.className || '').toLowerCase().split(/\s+/).includes(c));
    const mediaURL = raw => {
      if (typeof raw !== 'string' || !raw || raw.length > 8192) return null;
      try {
        const url = new URL(raw, page.href);
        if (url.protocol !== 'https:' || url.username || url.password || url.port || url.hash) return null;
        const host = url.hostname.toLowerCase();
        if (!['joyreactor.com', 'joyreactor.cc'].some(h => host === h || host.endsWith('.' + h))) return null;
        if (!url.pathname.startsWith('/pics/post/') || /%(?:2f|5c)/i.test(url.pathname) ||
            !/\.(?:gif|jpe?g|png|webp|mp4|webm)$/i.test(url.pathname) ||
            url.pathname.toLowerCase().split('/').some(p => ['avatar','comment','comments','thumb','thumbs','thumbnail','preview'].includes(p))) return null;
        return url.href;
      } catch (_) { return null; }
    };
    const all = Array.from(document.querySelectorAll('article,.postContainer,.postcontainer,.post,.content,[data-post-id],[data-postid],[id^="post"]')).slice(0, 2000);
    for (const root of all) {
      if (excluded(root)) continue;
      const explicit = identity(root);
      if (explicit) { if (explicit === postID) roots.add(root); continue; }
      const ids = new Set();
      for (const link of Array.from(root.querySelectorAll('a[href]')).slice(0, 500)) {
        let owner = link.parentElement;
        while (owner && owner !== root && !isRoot(owner) && !excluded(owner)) owner = owner.parentElement;
        if (owner !== root) continue;
        try {
          const url = new URL(link.getAttribute('href'), page.href);
          const match = url.pathname.match(/^\/post\/([1-9][0-9]{0,19})\/?$/);
          if (url.protocol === 'https:' && !url.port && !url.username && !url.password &&
              family(url.hostname) === family(page.hostname) && match) ids.add(match[1]);
        } catch (_) {}
      }
      if (ids.size === 1 && ids.has(postID)) roots.add(root);
    }
    if (!roots.size || roots.size > 40) return {joyReactor: {postID, items}, capped};
    const belongs = node => {
      let content = false;
      for (let current = node; current; current = current.parentElement) {
        if (excluded(current)) return false;
        const id = identity(current);
        if (id && id !== postID) return false;
        if (current.classList?.contains('post-content') || current.classList?.contains('post_content')) content = true;
        if (roots.has(current)) return content;
        if (current !== node && isRoot(current)) return false;
      }
      return false;
    };
    for (const node of Array.from(document.querySelectorAll('.post-content a,.post-content img,.post-content video,.post-content source,.post_content a,.post_content img,.post_content video,.post_content source')).slice(0, 4000)) {
      if (!belongs(node)) continue;
      if (node.tagName === 'IMG') {
        const link = node.closest('a');
        if (link && belongs(link) && ['data-original','data-full','href'].some(key => mediaURL(link.getAttribute(key)))) continue;
      }
      const keys = node.tagName === 'A' ? ['data-original','data-full','href'] : ['data-original','data-full','data-src','src'];
      const url = keys.map(key => mediaURL(node.getAttribute(key))).find(Boolean) ||
        (node.tagName === 'VIDEO' ? mediaURL(node.currentSrc) : null);
      if (!url || seen.has(url)) continue;
      if (items.length >= 150) { capped = true; break; }
      seen.add(url);
      const row = {url, title: String(node.getAttribute('alt') || node.getAttribute('title') || '').slice(0, 300)};
      const width = Number(node.getAttribute('width')), height = Number(node.getAttribute('height'));
      if (Number.isInteger(width) && width > 0 && width <= 32768) row.width = width;
      if (Number.isInteger(height) && height > 0 && height <= 32768) row.height = height;
      items.push(row);
    }
    return {joyReactor: {postID, items}, capped};
  };

  this.scan = function () {
    const pageURL = String(document.location.href || '');
    const title = String(document.title || '').trim().slice(0, 300);
    const base = {version: 1, pageURL, title, mode: 'generic', postID: '', matchedPost: false, items: [], capped: false};
    let page;
    try { page = new URL(pageURL); } catch (_) { return base; }
    if (page.protocol !== 'https:' || page.username || page.password || pageURL.length > 8192) return base;
    const host = page.hostname.toLowerCase();
    const rule34ID = rule34PostID(page);
    if (rule34ID) return Object.assign(base, scanRule34Post(page, rule34ID));
    if (['pixiv.net', 'www.pixiv.net'].includes(host)) {
      // Pixiv originals require their artwork metadata. The visible in-app
      // browser has a separate user-invoked asynchronous metadata reader.
      return base;
    }
    if (['joyreactor.com','www.joyreactor.com','joyreactor.cc','www.joyreactor.cc'].includes(host) && !page.port) {
      const post = page.pathname.match(/^\/post\/([1-9][0-9]{0,19})\/?$/);
      return post ? Object.assign(base, scanJoyReactor(page, post[1])) : base;
    }
    if (xHosts.includes(host)) {
      return Object.assign(base, {mode: 'xPost'}, scanX());
    }
    if (instagramHosts.includes(host) && !page.port) {
      const story = instagramStoryFor(page);
      if (story) return Object.assign(base, {mode: 'instagramStory', storyID: story.id}, scanInstagramStory(page, story));
      const photo = page.pathname.match(/^\/(?:[A-Za-z0-9._]{1,30}\/)?p\/([A-Za-z0-9_-]{1,100})\/?$/);
      if (photo) return Object.assign(base, scanInstagramPost(photo[1], true));
      // A sign-in page must never become a list of suggested account pictures.
      if (/^\/accounts\/login\/?$/.test(page.pathname)) return base;
      const reel = page.pathname.match(/^\/(?:reel|reels)\/([A-Za-z0-9_-]{1,100})\/?$/);
      if (reel) {
        return Object.assign(base, {mode: 'instagramReel'}, scanGeneric(true),
          {instagramMedia: scanInstagramPost(reel[1]).instagramMedia});
      }
    }
    if (['snapchat.com', 'www.snapchat.com', 'story.snapchat.com'].includes(host) && !page.port &&
        /^\/(?:spotlight|t)\/[A-Za-z0-9_-]{1,300}\/?$/.test(page.pathname)) {
      return Object.assign(base, scanGeneric(true));
    }
    if (['facebook.com', 'www.facebook.com', 'm.facebook.com', 'mbasic.facebook.com', 'web.facebook.com', 'fb.watch', 'www.fb.watch'].includes(host) && !page.port &&
        (host.endsWith('fb.watch') || /^\/(?:share\/[rv]\/|reels?\/|watch\/?$|(?:[A-Za-z0-9._-]+\/)?videos\/)/.test(page.pathname))) {
      return Object.assign(base, scanGeneric(true));
    }
    if (['youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com', 'youtu.be'].includes(host)) return base;
    return Object.assign(base, scanGeneric(false));
  };
  // A previous share can finalize after the next share has started. Each
  // invocation owns its timer and completes its own preprocessing callback.
  this.finalize = function () {};
  this.run = function (args) {
    let result;
    try { result = this.scan(); }
    catch (_) {
      result = {version: 1, pageURL: '', title: '', mode: 'generic', postID: '', matchedPost: false, items: [], capped: false};
    }
    const initial = result;
    let attempts = 0, finished = false, timer = null;
    const finish = value => {
      if (finished) return;
      finished = true;
      if (timer !== null) clearTimeout(timer);
      args.completionFunction(value);
    };
    const needsSource = value => value.mode === 'xPost' &&
      (!value.matchedPost || value.xVideoState === 'sourcePending');
    const poll = () => {
      if (finished) return;
      if (!needsSource(result) || attempts >= 10) { finish(result); return; }
      attempts++;
      timer = setTimeout(() => {
        timer = null;
        if (finished) return;
        try { result = this.scan(); }
        catch (_) { finish(initial); return; }
        if (result.pageURL !== initial.pageURL) {
          // Never switch to another post while the user's share is pending.
          finish(Object.assign({}, initial, {matchedPost: false, items: [], xVideoCount: 0, xVideoState: 'none',
            xDiscovery: {resourceAPI: 'unread', resourceEntries: 0, resourceMasters: 0,
              videoPosters: 0, containerPosters: 0, missingPosters: 0, ambiguousPosters: 0,
              captureState: 'unread', captureMasters: 0}}));
          return;
        }
        poll();
      }, 200);
    };
    poll();
  };
})();
