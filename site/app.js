(() => {
  const REPO = 'kafkasja/FileManager';

  function formatBytes(bytes) {
    if (!Number.isFinite(bytes) || bytes <= 0) return '';
    const mb = bytes / (1024 * 1024);
    return mb >= 10 ? `${mb.toFixed(1)} MB` : `${mb.toFixed(2)} MB`;
  }

  function formatDate(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return '';
    return d.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' });
  }

  function detectPlatform() {
    const ua = navigator.userAgent || '';
    if (/CrOS/i.test(ua)) return 'chromebook';
    if (/Android/i.test(ua)) return 'android';
    if (/Windows/i.test(ua)) return 'windows';
    if (/iPhone|iPad|iPod/i.test(ua)) return 'ios';
    if (/Macintosh|Mac OS X/i.test(ua)) return 'macos';
    return 'other';
  }

  function applyPlatformHints() {
    const plat = detectPlatform();
    const androidCard = document.querySelector('[data-platform="android"]');
    const windowsCard = document.querySelector('[data-platform="windows"]');
    const androidBtn = document.getElementById('dl-android');
    const windowsBtn = document.getElementById('dl-windows');
    const unsupported = document.getElementById('unsupported-os-note');

    const guideAndroid = document.getElementById('guide-android');
    const guideWindows = document.getElementById('guide-windows');
    const guideChromebook = document.getElementById('guide-chromebook');

    if (plat === 'windows' && windowsCard && androidCard) {
      windowsCard.classList.add('is-recommended');
      windowsCard.querySelector('.rec-badge').hidden = false;
      windowsBtn.classList.add('btn-primary');
      androidBtn.classList.remove('btn-primary');
      if (guideAndroid) guideAndroid.open = false;
      if (guideWindows) guideWindows.open = true;
    } else if ((plat === 'android' || plat === 'chromebook') && androidCard) {
      androidCard.classList.add('is-recommended');
      const badge = androidCard.querySelector('.rec-badge');
      badge.textContent = plat === 'chromebook' ? 'For Chromebook' : 'Your device';
      badge.hidden = false;
      if (plat === 'chromebook') {
        if (guideAndroid) guideAndroid.open = false;
        if (guideChromebook) guideChromebook.open = true;
      }
    } else if ((plat === 'ios' || plat === 'macos') && unsupported) {
      unsupported.hidden = false;
    }
  }

  function applyRelease(data) {
    if (!data || !data.tag) return;

    const verEl = document.getElementById('release-version');
    if (verEl) verEl.textContent = data.tag;

    const dateText = formatDate(data.published_at);
    const dateEl = document.getElementById('release-date');
    if (dateEl && dateText) dateEl.textContent = `Released ${dateText}`;

    const pageLink = document.getElementById('release-page-link');
    if (pageLink && data.html_url) pageLink.href = data.html_url;

    const updateAsset = (key, btnId, metaId, sumId, wrapId) => {
      const asset = data.assets && data.assets[key];
      const btn = document.getElementById(btnId);
      const meta = document.getElementById(metaId);
      const sum = document.getElementById(sumId);
      const wrap = document.getElementById(wrapId);
      if (!asset || !asset.url) return;

      if (btn) btn.href = asset.url;
      if (meta) {
        meta.textContent = '';
        const code = document.createElement('code');
        code.textContent = asset.name;
        meta.appendChild(code);
        const size = formatBytes(asset.size);
        if (size) meta.appendChild(document.createTextNode(` \u00b7 ${size}`));
      }
      if (sum && wrap) {
        if (asset.sha256) {
          sum.textContent = asset.sha256;
          wrap.hidden = false;
        } else {
          wrap.hidden = true;
        }
      }
    };

    updateAsset('android', 'dl-android', 'meta-android', 'sum-android', 'sum-wrap-android');
    updateAsset('windows', 'dl-windows', 'meta-windows', 'sum-windows', 'sum-wrap-windows');
  }

  async function loadReleaseData() {
    let localTag = null;
    try {
      const res = await fetch('./release.json', { cache: 'no-cache' });
      if (res.ok) {
        const data = await res.json();
        localTag = data.tag || null;
        applyRelease(data);
      }
    } catch {
      // Static fallback links in index.html remain active.
    }

    // Background check against GitHub API in case a newer release was published before Pages rebuilt.
    try {
      const res = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, {
        headers: { Accept: 'application/vnd.github+json' },
      });
      if (!res.ok) return;
      const rel = await res.json();
      if (!rel || !rel.tag_name) return;
      const assets = rel.assets || [];
      const apk = assets.find((a) => /^KFM-android-.*\.apk$/i.test(a.name)) || assets.find((a) => /\.apk$/i.test(a.name));
      const win = assets.find((a) => /^KFM-windows-.*\.zip$/i.test(a.name)) || assets.find((a) => /\.zip$/i.test(a.name));
      if (rel.tag_name === localTag && (!apk || !win)) return;
      if (rel.tag_name !== localTag) {
        applyRelease({
          tag: rel.tag_name,
          published_at: rel.published_at,
          html_url: rel.html_url,
          assets: {
            android: apk ? { name: apk.name, size: apk.size, url: apk.browser_download_url } : null,
            windows: win ? { name: win.name, size: win.size, url: win.browser_download_url } : null,
          },
        });
      }
    } catch {
      // Ignore rate limits or offline errors; release.json already populated the page.
    }
  }

  function wireCopyButtons() {
    document.querySelectorAll('.copy-btn').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const target = document.getElementById(btn.dataset.copyTarget);
        if (!target) return;
        const text = target.textContent.trim();
        try {
          await navigator.clipboard.writeText(text);
          const orig = btn.textContent;
          btn.textContent = 'Copied';
          setTimeout(() => { btn.textContent = orig; }, 1600);
        } catch {
          // Clipboard API unavailable (e.g. non-HTTPS local preview).
        }
      });
    });
  }

  applyPlatformHints();
  wireCopyButtons();
  loadReleaseData();
})();
