/* ═══════════════════════════════════════════════════════════════════
   WinOptimizer — app.js
   ───────────────────────────────────────────────────────────────────
   BACKEND BRIDGE:
   All system operations go through the `API` object.
   For C# (WebView2 / IPC), Python (Flask/FastAPI), or C++ (named pipe)
   integration, replace only the methods in this object.

   C# example (WebView2):
     window.chrome.webview.postMessage({ cmd:'setTweak', key, val })
   Python example (fetch):
     fetch(`http://localhost:5000/api/${cmd}`, { method:'POST', body:JSON.stringify(data) })
   ═══════════════════════════════════════════════════════════════════ */

const API = {
  /* ── General ── */
  async exec(cmd, data = {}) {
    // REPLACE THIS: add your backend call here
    // C#: window.chrome.webview.postMessage({ cmd, ...data })
    // Py: await fetch(`/api/${cmd}`, { method:'POST', body: JSON.stringify(data) })
    console.log('[API]', cmd, data);
    return { ok: true };
  },

  async setTweak(key, enabled) { return this.exec('setTweak', { key, enabled }); },
  async removeUWP(packages)    { return this.exec('removeUWP', { packages }); },
  async setStartup(name, en)   { return this.exec('setStartup', { name, enabled: en }); },
  async downloadApp(repo, name){ return this.exec('downloadApp', { repo, name }); },
  async cleanItems(items)      { return this.exec('cleanItems', { items }); },
  async setDNS(adapter, dns)   { return this.exec('setDNS', { adapter, dns }); },
  async flushDNS()             { return this.exec('flushDNS'); },
  async ping(host)             { return this.exec('ping', { host }); },
  async getHardware()          { return this.exec('getHardware'); },
  async backup()               { return this.exec('backup'); },
  async getMetrics()           { return this.exec('getMetrics'); }, // CPU / RAM / Disk %
};

/* ═══════════════════════════════════════════════════════════════════
   STATUS / TOAST
   ═══════════════════════════════════════════════════════════════════ */
let _toastTimer = null;
function st(msg, state) {
  // state: null = busy | true = ok | false = error
  const dot   = document.getElementById('dot');
  const ftxt  = document.getElementById('ftxt');
  const toast = document.getElementById('toast');

  ftxt.textContent = msg;
  dot.className = 'status-dot' + (state === null ? ' busy' : state === false ? ' err' : '');

  if (_toastTimer) clearTimeout(_toastTimer);
  toast.textContent = msg;
  toast.className = 'show';
  _toastTimer = setTimeout(() => {
    toast.className = '';
    if (state !== null) {
      dot.className = 'status-dot';
      ftxt.textContent = 'Ready';
    }
  }, state === null ? 99999 : 2400);
}

function stReset() {
  document.getElementById('dot').className = 'status-dot';
  document.getElementById('ftxt').textContent = 'Ready';
  document.getElementById('toast').className = '';
}

/* ═══════════════════════════════════════════════════════════════════
   HEADER METRICS (simulated — replace with API.getMetrics() when backend is ready)
   ═══════════════════════════════════════════════════════════════════ */
function animateMetric(id, target) {
  const fill = document.getElementById(id);
  if (!fill) return;
  setTimeout(() => { fill.style.width = target + '%'; }, 50);
  document.getElementById(id + 'Val').textContent = target + '%';
}

function initMetrics() {
  // Simulated — replace with: const m = await API.getMetrics(); animateMetric('cpu', m.cpu); ...
  animateMetric('cpu',  42);
  animateMetric('ram',  67);
  animateMetric('disk', 23);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB NAVIGATION
   ═══════════════════════════════════════════════════════════════════ */
const TABS = [rWin, rUWP, rStartup, rApps, rCleaner, rDNS, rHW, rOpts];

function go(i, el) {
  document.querySelectorAll('.tab').forEach(t => t.classList.remove('on'));
  el.classList.add('on');
  TABS[i]();
}

/* ═══════════════════════════════════════════════════════════════════
   HELPERS
   ═══════════════════════════════════════════════════════════════════ */
function setHTML(html) {
  document.getElementById('body').innerHTML = `<div class="tab-content">${html}</div>`;
}

/* Toggle row with risk level badge
   risk: 'low' | 'med' | 'high'   sub: short description (optional) */
function tog(key, label, risk = 'low', sub = '') {
  const riskLabel = { low: 'Safe', med: 'Caution', high: 'Risky' };
  return `
  <div class="row">
    <div class="row-left">
      <span class="lbl">${label}</span>
      ${sub ? `<span class="lbl-sub">${sub}</span>` : ''}
    </div>
    <span class="risk ${risk}">${riskLabel[risk]}</span>
    <label class="tgl">
      <input type="checkbox" onchange="API.setTweak('${key}', this.checked); st(this.checked ? 'Enabled: ${label.slice(0,30)}' : 'Disabled: ${label.slice(0,30)}', true)">
      <span class="sl"></span>
    </label>
  </div>`;
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 0 — WINDOWS TWEAKS
   ═══════════════════════════════════════════════════════════════════ */
function rWin() {
  setHTML(`
    <div class="search-wrap">
      <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.35-4.35"/></svg>
      <input class="inp" id="tweak-search" placeholder="Search tweaks..." oninput="filterTweaks(this.value)">
    </div>

    <div id="tweaks-list">
      <div class="sec">System</div>
      ${tog('recall',     'Disable Recall / Copilot+ Recall',            'high', 'AI feature that continuously captures screenshots')}
      ${tog('longpath',   'Enable Long Paths (Long Path support)',        'low',  'Removes the MAX_PATH = 260 character limit')}
      ${tog('tpm',        'Bypass TPM 2.0 check',                        'high', 'May be required for dual-boot or VM scenarios')}
      ${tog('sensors',    'Disable sensor services',                     'low')}
      ${tog('cast',       'Remove Cast to Device',                       'low')}
      ${tog('photo',      'Restore classic photo viewer',                'low')}
      ${tog('vbs',        'Disable Virtualisation-Based Security (VBS)', 'high', 'Improves performance but removes a security layer')}

      <div class="sec">Privacy &amp; Telemetry</div>
      ${tog('telemetry',  'Disable telemetry services',                  'med', 'Stops DiagTrack and dmwappushservice')}
      ${tog('cortana',    'Disable Cortana',                             'low')}
      ${tog('msads',      'Disable Start menu advertisements',           'low')}
      ${tog('edgetel',    'Disable Edge telemetry',                      'low')}
      ${tog('edgedisc',   'Disable Edge Discover',                       'low')}
      ${tog('copilot',    'Disable Copilot AI',                          'low')}
      ${tog('phonelnk',   'Disable Phone Link suggestions',              'low')}
      ${tog('manifv2',    'Extend Edge/Chrome Manifest v2 support',      'low')}
      ${tog('officetel',  'Disable Office telemetry',                    'low')}

      <div class="sec">Windows Update</div>
      ${tog('autoupd',    'Stop automatic updates',                      'high', 'Security patches may be delayed')}
      ${tog('storeupd',   'Stop Microsoft Store updates',                'med')}
      ${tog('insider',    'Disable Insider / preview service',           'low')}
      ${tog('drivers',    'Exclude drivers from Windows Update',         'med', 'You will need to manage drivers manually')}

      <div class="sec">Taskbar &amp; Interface</div>
      ${tog('tbleft',     'Align taskbar to the left',                   'low')}
      ${tog('widgets',    'Disable Widgets',                             'low')}
      ${tog('news',       'Hide News &amp; Interests',                   'low')}
      ${tog('search',     'Hide Search icon',                            'low')}
      ${tog('weather',    'Hide Weather icon',                           'low')}
      ${tog('menudelay',  'Remove menu delay',                           'low')}
      ${tog('classicctx', 'Enable classic right-click context menu',     'low')}
      ${tog('compact',    'Enable compact mode in Explorer',             'low')}
      ${tog('snap',       'Disable Snap Assist',                         'low')}

      <div class="sec">Gaming &amp; Performance</div>
      ${tog('gamemode',   'Enable Game Mode',                            'low')}
      ${tog('gamebar',    'Disable Game Bar',                            'low')}
      ${tog('hpet',       'Disable HPET',                               'med', 'May cause instability on some older systems')}
      ${tog('utc',        'Enable UTC clock (dual-boot)',                'med')}
      ${tog('onedrive',   'Disable OneDrive',                            'low')}
    </div>
  `);
}

function filterTweaks(val) {
  const v = val.toLowerCase();
  document.querySelectorAll('#tweaks-list .row').forEach(r => {
    const text = r.querySelector('.lbl')?.textContent.toLowerCase() || '';
    r.style.display = text.includes(v) ? '' : 'none';
  });
  // Hide section headers when all children are hidden
  document.querySelectorAll('#tweaks-list .sec').forEach(sec => {
    let next = sec.nextElementSibling;
    let allHidden = true;
    while (next && !next.classList.contains('sec')) {
      if (next.style.display !== 'none') allHidden = false;
      next = next.nextElementSibling;
    }
    sec.style.display = allHidden ? 'none' : '';
  });
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 1 — UWP
   ═══════════════════════════════════════════════════════════════════ */
const uwpList = [
  { n: 'Microsoft.BingWeather',                  c: 'ok'   },
  { n: 'Microsoft.GetHelp',                      c: 'ok'   },
  { n: 'Microsoft.Getstarted',                   c: 'ok'   },
  { n: 'Microsoft.MicrosoftSolitaireCollection', c: 'ok'   },
  { n: 'Microsoft.People',                       c: 'ok'   },
  { n: 'Microsoft.WindowsMaps',                  c: 'ok'   },
  { n: 'Microsoft.ZuneMusic',                    c: 'ok'   },
  { n: 'Microsoft.ZuneVideo',                    c: 'ok'   },
  { n: 'Microsoft.WindowsFeedbackHub',           c: 'ok'   },
  { n: 'Microsoft.Windows.DevHome',              c: 'ok'   },
  { n: 'Clipchamp.Clipchamp',                    c: 'ok'   },
  { n: 'Microsoft.MicrosoftOfficeHub',           c: 'ok'   },
  { n: 'Microsoft.YourPhone',                    c: 'warn' },
  { n: 'Microsoft.Xbox.TCUI',                    c: 'warn' },
  { n: 'Microsoft.XboxGameOverlay',              c: 'warn' },
  { n: 'Microsoft.XboxGamingOverlay',            c: 'warn' },
  { n: 'Microsoft.OneDriveSync',                 c: 'bad'  },
  { n: 'Microsoft.Copilot',                      c: 'bad'  },
];
const badgeTxt = { ok: 'Removable', warn: 'Caution', bad: 'Critical' };

function rUWP() {
  setHTML(`
    <div class="flex gap-8" style="align-items:center;margin-bottom:12px">
      <div class="search-wrap" style="flex:1;margin-bottom:0">
        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.35-4.35"/></svg>
        <input class="inp" placeholder="Search packages..." oninput="filterU(this.value)" id="us">
      </div>
      <label style="display:flex;align-items:center;gap:6px;font-size:12px;color:var(--t2);white-space:nowrap">
        <input type="checkbox" style="accent-color:var(--ac)" onchange="document.querySelectorAll('.ucb').forEach(c=>c.checked=this.checked)">
        Select All
      </label>
    </div>

    <div id="ul">
      ${uwpList.map(a => `
      <div class="cb-row ur" data-n="${a.n.toLowerCase()}">
        <input class="ucb" type="checkbox">
        <span style="flex:1;font-family:monospace;font-size:11.5px">${a.n}</span>
        <span class="badge ${a.c}">${badgeTxt[a.c]}</span>
      </div>`).join('')}
    </div>

    <div class="flex gap-8 mt-14 pt-14 bdt">
      <button class="btn d" onclick="removeUWP()">Remove</button>
      <button class="btn" onclick="st('List refreshed', true)">Refresh</button>
      <button class="btn ml-auto" onclick="st('Restoring all UWP packages...',null);setTimeout(()=>st('Restored',true),2000)">Restore All</button>
    </div>
  `);
}

function filterU(v) {
  document.querySelectorAll('.ur').forEach(r =>
    r.style.display = r.dataset.n.includes(v.toLowerCase()) ? '' : 'none'
  );
}

async function removeUWP() {
  const pkgs = [...document.querySelectorAll('.ucb:checked')]
    .map(c => c.closest('.ur').querySelector('span').textContent);
  if (!pkgs.length) { st('No packages selected', false); return; }
  st(`Removing ${pkgs.length} package(s)...`, null);
  await API.removeUWP(pkgs);
  setTimeout(() => st(`${pkgs.length} package(s) removed`, true), 1800);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 2 — STARTUP
   ═══════════════════════════════════════════════════════════════════ */
const startItems = [
  { n: 'SecurityHealth',    p: 'C:\\WINDOWS\\system32\\SecurityHealthSystray.exe', t: 'HKLM:Run' },
  { n: 'RtkAudUService',    p: '...\\realtekservice.exe -background',               t: 'HKLM:Run' },
  { n: 'OneDrive',          p: '...\\OneDrive.exe /background',                     t: 'HKCU:Run' },
  { n: 'EpicGamesLauncher', p: '...\\EpicGamesLauncher.exe -silent',                t: 'HKCU:Run' },
  { n: 'Lunar Client',      p: '...\\Lunar Client.exe --hidden',                    t: 'HKCU:Run' },
  { n: 'SunJavaUpdateSched',p: '...\\jusched.exe',                                  t: 'HKLMWoW:Run' },
  { n: 'RustDesk Tray',     p: 'C:\\Program Files\\RustDesk\\RustDesk.exe',         t: 'LMStartupFolder' },
];

function rStartup() {
  setHTML(`
    <table class="tbl">
      <thead>
        <tr>
          <th style="width:24px"></th>
          <th>Name</th>
          <th>Path</th>
          <th>Registry</th>
        </tr>
      </thead>
      <tbody>
        ${startItems.map(s => `
        <tr>
          <td><input type="checkbox" style="accent-color:var(--ac)"></td>
          <td style="font-weight:600">${s.n}</td>
          <td class="mono muted small" style="max-width:380px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap" title="${s.p}">${s.p}</td>
          <td><span class="badge info">${s.t}</span></td>
        </tr>`).join('')}
      </tbody>
    </table>
    <div class="flex gap-8 mt-14">
      <button class="btn d" onclick="st('Selected items removed', true)">Remove</button>
      <button class="btn"   onclick="st('Refreshed', true)">Refresh</button>
      <button class="btn"   onclick="st('Backup created', true)">Back Up</button>
    </div>
  `);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 3 — APPLICATIONS
   ═══════════════════════════════════════════════════════════════════ */
const githubApps = [
  { n: '7-Zip',              repo: 'ip7zip/7zip',                                cat: 'Tools'    },
  { n: 'WinRAR',             repo: null,                                          cat: 'Tools'    },
  { n: 'Mozilla Firefox',    repo: 'mozilla-releases/firefox',                   cat: 'Internet' },
  { n: 'Ungoogled Chromium', repo: 'ungoogled-software/ungoogled-chromium-windows', cat: 'Internet' },
  { n: 'Brave',              repo: 'brave/brave-browser',                        cat: 'Internet' },
  { n: 'Vivaldi',            repo: null,                                          cat: 'Internet' },
  { n: 'Tor Browser',        repo: 'torproject/tor-browser',                     cat: 'Internet' },
  { n: 'Notepad++',          repo: 'notepad-plus-plus/notepad-plus-plus',        cat: 'Dev'      },
  { n: 'VS Codium',          repo: 'VSCodium/vscodium',                          cat: 'Dev'      },
  { n: 'Git',                repo: 'git-for-windows/git',                        cat: 'Dev'      },
  { n: 'GitHub Desktop',     repo: 'desktop/desktop',                            cat: 'Dev'      },
  { n: 'FileZilla',          repo: null,                                          cat: 'Dev'      },
  { n: 'VLC Media Player',   repo: 'videolan/vlc',                               cat: 'Media'    },
  { n: 'PotPlayer',          repo: null,                                          cat: 'Media'    },
  { n: 'GIMP',               repo: 'GNOME/gimp',                                 cat: 'Media'    },
  { n: 'Foobar2000',         repo: null,                                          cat: 'Media'    },
  { n: 'LibreOffice',        repo: 'LibreOffice/LibreOffice',                    cat: 'System'   },
  { n: 'SumatraPDF',         repo: 'sumatrapdfreader/sumatrapdf',                cat: 'System'   },
  { n: 'OpenShell',          repo: 'Open-Shell/Open-Shell-Menu',                 cat: 'System'   },
  { n: 'RustDesk',           repo: 'rustdesk/rustdesk',                          cat: 'System'   },
];

function rApps() {
  const cats = [...new Set(githubApps.map(a => a.cat))];
  setHTML(`
    <div style="display:grid;grid-template-columns:1fr 1fr;gap:0 28px">
      ${cats.map(cat => `
      <div>
        <div class="sec">${cat} <span class="sec-count">${githubApps.filter(a=>a.cat===cat).length}</span></div>
        ${githubApps.filter(a => a.cat === cat).map(a => `
        <div class="cb-row app-cb" data-repo="${a.repo || ''}" data-name="${a.n}">
          <input type="checkbox" style="accent-color:var(--ac)">
          <span style="flex:1">${a.n}</span>
          <span class="badge ${a.repo ? 'info' : 'ok'}" style="font-size:9px">${a.repo ? 'GitHub' : 'Web'}</span>
        </div>`).join('')}
      </div>`).join('')}
    </div>

    <div class="flex gap-8 mt-16 pt-14 bdt" style="align-items:center">
      <label style="display:flex;align-items:center;gap:6px;font-size:12px;color:var(--t2)">
        <input type="checkbox" style="accent-color:var(--ac)" onchange="document.querySelectorAll('.app-cb input').forEach(c=>c.checked=this.checked)">
        Select All
      </label>
      <div class="ml-auto flex gap-8" style="align-items:center">
        <label style="display:flex;align-items:center;gap:5px;font-size:12px;color:var(--t2)">
          <input type="checkbox" style="accent-color:var(--ac)" id="autoInst">
          Install after download
        </label>
        <button class="btn p" onclick="startDownload()">Download Latest</button>
      </div>
    </div>
    <div id="dlArea"></div>
  `);
}

function startDownload() {
  const sel = [...document.querySelectorAll('.app-cb input:checked')]
    .map(c => c.closest('.app-cb').dataset.name);
  if (!sel.length) { st('No application selected', false); return; }

  const area = document.getElementById('dlArea');
  area.innerHTML = sel.map((name, i) => {
    const app = githubApps.find(a => a.n === name);
    return `
    <div class="dl-item" id="dlrow${i}">
      <span class="dl-name">${name}</span>
      <span class="dl-src">${app.repo || 'Official site'}</span>
      <span class="dl-status" id="dls${i}">Waiting...</span>
      <div style="width:90px"><div class="prog-wrap"><div class="prog" id="dlp${i}" style="width:0%"></div></div></div>
    </div>`;
  }).join('');

  sel.forEach((name, i) => {
    setTimeout(() => {
      document.getElementById(`dls${i}`).innerHTML = '<span class="spin"></span>';
      let p = 0;
      const iv = setInterval(() => {
        p += Math.random() * 22 + 8;
        if (p >= 100) {
          p = 100;
          clearInterval(iv);
          const s = document.getElementById(`dls${i}`);
          s.textContent = 'Done';
          s.style.color = '#4ade80';
        }
        const bar = document.getElementById(`dlp${i}`);
        if (bar) bar.style.width = Math.min(p, 100) + '%';
      }, 280);
    }, i * 550);
  });

  st(`Downloading ${sel.length} application(s) from GitHub...`, null);
  setTimeout(() => st('All downloads complete', true), sel.length * 550 + 3000);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 4 — CLEANER
   ═══════════════════════════════════════════════════════════════════ */
const cleanItems = [
  { l: 'Temporary files',            s: '1.2 GB', p: 85 },
  { l: 'Cache',                      s: '456 MB', p: 45 },
  { l: 'Browser history',            s: '89 MB',  p: 20 },
  { l: 'Recycle Bin',                s: '234 MB', p: 30 },
  { l: 'Old Windows Update files',   s: '3.1 GB', p: 95 },
  { l: 'Error logs',                 s: '12 MB',  p: 8  },
  { l: 'Thumbnail cache',            s: '78 MB',  p: 18 },
];

function rCleaner() {
  setHTML(`
    ${cleanItems.map(it => `
    <div class="stat-card" style="margin-bottom:6px">
      <label>
        <input type="checkbox" checked style="accent-color:var(--ac)">
        <span>${it.l}</span>
      </label>
      <span style="font-size:12px;color:#a78bfa;min-width:65px;text-align:right;font-weight:600">${it.s}</span>
      <div style="width:80px">
        <div class="clean-bar"><div class="clean-fill" style="width:${it.p}%"></div></div>
      </div>
    </div>`).join('')}

    <div class="flex gap-10 mt-16 pt-14 bdt" style="align-items:center">
      <span style="font-size:12px;color:var(--t2)">Total: <strong style="color:#a78bfa;font-size:13px">5.2 GB</strong></span>
      <div class="ml-auto flex gap-8">
        <button class="btn" onclick="rescan()">Re-scan</button>
        <button class="btn d" onclick="doClean()">Clean</button>
      </div>
    </div>
  `);
}

function rescan() {
  st('Scanning...', null);
  setTimeout(() => st('Scan complete — 5.2 GB found', true), 1600);
}

async function doClean() {
  const sel = [...document.querySelectorAll('.stat-card input:checked')]
    .map(c => c.closest('.stat-card').querySelector('span').textContent);
  st('Cleaning...', null);
  await API.cleanItems(sel);
  setTimeout(() => st('5.2 GB cleaned', true), 2000);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 5 — DNS & PING
   ═══════════════════════════════════════════════════════════════════ */

/* Preset data — populate this object from NetworkManager on the C# side */
const DNS_PRESETS = {
  Cloudflare: {
    v4p: '1.1.1.1',              v4s: '1.0.0.1',
    v6p: '2606:4700:4700::1111', v6s: '2606:4700:4700::1001',
  },
  Google: {
    v4p: '8.8.8.8',              v4s: '8.8.4.4',
    v6p: '2001:4860:4860::8888', v6s: '2001:4860:4860::8844',
  },
  Quad9: {
    v4p: '9.9.9.9',              v4s: '149.112.112.112',
    v6p: '2620:fe::fe',           v6s: '2620:fe::9',
  },
  OpenDNS: {
    v4p: '208.67.222.222',       v4s: '208.67.220.220',
    v6p: '2620:119:35::35',       v6s: '2620:119:53::53',
  },
};

const defaultPings = [
  { h: 'google.com',        ms: 18 },
  { h: 'cloudflare.com',    ms: 12 },
  { h: 'github.com',        ms: 31 },
  { h: 'turktelekom.com.tr',ms: 8  },
];

function pingColor(ms) {
  if (ms <= 20) return 'good';
  if (ms <= 50) return 'mid';
  return 'slow';
}

function pingRow(h, ms) {
  const cls = pingColor(ms);
  const clr = cls === 'good' ? '#4ade80' : cls === 'mid' ? '#fbbf24' : '#f87171';
  return `
  <div class="ping-row">
    <span style="font-size:12px;min-width:155px">${h}</span>
    <span class="mono" style="font-size:12px;color:${clr};min-width:55px">${ms} ms</span>
    <div class="pbar"><div class="pfill ${cls}" style="width:${Math.min(ms * 1.5, 100)}%"></div></div>
  </div>`;
}

/* Fill IPv4 or IPv6 fields from a preset button click
   ver: 'v4' | 'v6'   name: preset key | null = clear */
function fillPreset(ver, name) {
  document.querySelectorAll(`.dns-preset[data-ver="${ver}"]`).forEach(b => b.classList.remove('on'));
  if (name) document.querySelector(`.dns-preset[data-ver="${ver}"][data-name="${name}"]`)?.classList.add('on');

  const p = name ? DNS_PRESETS[name] : null;
  if (ver === 'v4') {
    document.getElementById('v4p').value = p ? p.v4p : '';
    document.getElementById('v4s').value = p ? p.v4s : '';
  } else {
    document.getElementById('v6p').value = p ? p.v6p : '';
    document.getElementById('v6s').value = p ? p.v6s : '';
  }
}

function dnsSection(ver) {
  const label = ver === 'v4' ? 'IPv4' : 'IPv6';
  const ids   = ver === 'v4' ? ['v4p', 'v4s'] : ['v6p', 'v6s'];
  const ph    = ver === 'v4'
    ? ['Primary  (e.g. 1.1.1.1)',       'Secondary  (e.g. 1.0.0.1)']
    : ['Primary  (e.g. 2606:4700::1111)', 'Secondary  (e.g. 2606:4700::1001)'];

  const presets = Object.keys(DNS_PRESETS);

  const note = ver === 'v6' ? `
  <div class="dns-note">
    <svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" style="flex-shrink:0;margin-top:1px"><circle cx="12" cy="12" r="10"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/></svg>
    IPv6 DNS only works if your Internet Service Provider (ISP) supports IPv6.
    If you are experiencing connectivity issues, log into your router's admin panel
    (usually 192.168.1.1) and ensure IPv6 is enabled.
  </div>` : '';

  return `
  <div class="dns-section">
    <div class="dns-section-head">
      <span class="dns-ver-badge ${ver}">${label}</span>
    </div>
    ${note}
    <div class="dns-presets">
      ${presets.map(n => `
      <button class="dns-preset" data-ver="${ver}" data-name="${n}"
        onclick="fillPreset('${ver}','${n}')">${n}</button>`).join('')}
      <button class="dns-preset clear" data-ver="${ver}"
        onclick="fillPreset('${ver}',null)">Clear</button>
    </div>
    <div class="dns-fields">
      <div class="dns-field-wrap">
        <span class="dns-field-label">Primary DNS</span>
        <input class="inp" id="${ids[0]}" placeholder="${ph[0]}" autocomplete="off" spellcheck="false">
      </div>
      <div class="dns-field-wrap">
        <span class="dns-field-label">Secondary DNS</span>
        <input class="inp" id="${ids[1]}" placeholder="${ph[1]}" autocomplete="off" spellcheck="false">
      </div>
    </div>
  </div>`;
}

function rDNS() {
  setHTML(`
    <div style="display:grid;grid-template-columns:1fr 1fr;gap:28px">

      <div>
        <div class="sec" style="margin-top:0">Network Adapter</div>
        <select class="inp" style="margin-bottom:14px">
          <option>MediaTek MT7921 Wi-Fi 6 802.11ax PCIe</option>
          <option>Ethernet Adapter</option>
        </select>

        ${dnsSection('v4')}
        ${dnsSection('v6')}

        <div class="flex gap-8 mt-10">
          <button class="btn p" onclick="applyDNS()">Apply</button>
          <button class="btn"   onclick="flushDNS()">Flush Cache</button>
        </div>
      </div>

      <div>
        <div class="sec" style="margin-top:0">Ping Test</div>
        <div class="flex gap-8" style="margin-bottom:12px">
          <input class="inp" placeholder="IP address or domain..." id="pi">
          <button class="btn p" onclick="doPing()">Ping</button>
        </div>
        <div id="pings">
          ${defaultPings.map(r => pingRow(r.h, r.ms)).join('')}
        </div>
      </div>

    </div>
  `);
}

async function applyDNS() {
  const v4p = document.getElementById('v4p')?.value.trim();
  const v4s = document.getElementById('v4s')?.value.trim();
  const v6p = document.getElementById('v6p')?.value.trim();
  const v6s = document.getElementById('v6s')?.value.trim();

  if (!v4p && !v6p) { st('At least one DNS address is required', false); return; }

  const payload = { v4p, v4s, v6p, v6s };
  st('Applying DNS settings...', null);

  /* C# integration:
     IPv4 → netsh interface ipv4 set dns "Adapter" static {v4p}
             netsh interface ipv4 add dns "Adapter" {v4s} index=2
     IPv6 → netsh interface ipv6 set dns "Adapter" static {v6p}
             netsh interface ipv6 add dns "Adapter" {v6s} index=2  */
  await API.setDNS('adapter', payload);
  setTimeout(() => st('DNS settings applied successfully', true), 1100);
}

async function flushDNS() {
  st('Flushing DNS cache...', null);
  await API.flushDNS();
  setTimeout(() => st('DNS cache flushed', true), 800);
}

function doPing() {
  const h = document.getElementById('pi').value.trim() || 'custom';
  const ms = Math.floor(Math.random() * 80) + 5;
  document.getElementById('pings').innerHTML += pingRow(h, ms);
  st(`${h} — ${ms} ms`, true);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 6 — HARDWARE
   ═══════════════════════════════════════════════════════════════════ */
const hwData = [
  {
    cat: 'Processor', icon: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="4" y="4" width="16" height="16" rx="2"/><rect x="9" y="9" width="6" height="6"/><path d="M9 2v2M15 2v2M9 20v2M15 20v2M2 9h2M2 15h2M20 9h2M20 15h2"/></svg>`,
    entries: [
      { n: 'AMD Ryzen 5 5600X', s: '6 Cores / 12 Threads · 3.7 GHz base · 4.6 GHz boost' },
      { n: 'Cache',              s: 'L1 384 KB · L2 3 MB · L3 32 MB · TDP 65 W' },
    ]
  },
  {
    cat: 'Graphics', icon: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="7" width="20" height="10" rx="2"/><path d="M6 11h4M14 11h4M6 14v-3M10 14v-3M14 14v-3M18 14v-3"/></svg>`,
    entries: [
      { n: 'NVIDIA GeForce RTX 3060', s: '12 GB GDDR6 · Driver 551.86 · CUDA 8704' },
      { n: 'NVIDIA HD Audio',          s: 'Status: OK' },
    ]
  },
  {
    cat: 'Memory', icon: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="8" width="20" height="8" rx="1"/><path d="M6 8V6M10 8V6M14 8V6M18 8V6M6 16v2M10 16v2M14 16v2M18 16v2"/></svg>`,
    entries: [
      { n: '16 GB DDR4-3200 Dual Channel', s: 'Slots 2/4 occupied · XMP Profile 1 enabled' },
    ]
  },
  {
    cat: 'Storage', icon: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/><path d="M3 12a9 3 0 0 0 18 0"/></svg>`,
    entries: [
      { n: 'Samsung 970 EVO Plus 1 TB (NVMe)', s: 'PCIe 3.0 x4 · Health: Good · 38°C' },
      { n: 'Seagate Barracuda 2 TB (HDD)',      s: '7200 RPM · SATA III · Health: Good' },
    ]
  },
  {
    cat: 'Network', icon: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M5 12.55a11 11 0 0 1 14.08 0"/><path d="M1.42 9a16 16 0 0 1 21.16 0"/><path d="M8.53 16.11a6 6 0 0 1 6.95 0"/><circle cx="12" cy="20" r="1"/></svg>`,
    entries: [
      { n: 'MediaTek MT7921 Wi-Fi 6 802.11ax', s: '2.4 / 5 GHz · Max 2402 Mbps' },
    ]
  },
  {
    cat: 'Peripherals', icon: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="6" width="20" height="12" rx="2"/><path d="M6 10h.01M10 10h.01M14 10h.01M18 10h.01M8 14h8"/></svg>`,
    entries: [
      { n: 'HID Keyboard × 2', s: 'Layout 0000041F · 12 Function Keys' },
      { n: 'HID Mouse',         s: 'Status: OK' },
    ]
  },
];

function rHW() {
  setHTML(`
    <div class="flex gap-8" style="margin-bottom:16px;justify-content:flex-end">
      <button class="btn sm" onclick="st('Copied', true)">Copy</button>
      <button class="btn sm p" onclick="st('Report saved', true)">Save</button>
    </div>
    <div class="hw-grid">
      ${hwData.map(g => `
      <div class="hw-card">
        <div class="hw-card-head">
          <div class="hw-icon">${g.icon}</div>
          <span class="hw-card-title">${g.cat}</span>
        </div>
        ${g.entries.map(e => `
        <div class="hw-entry">${e.n}</div>
        <div class="hw-sub">${e.s}</div>`).join('')}
      </div>`).join('')}
    </div>
  `);
}

/* ═══════════════════════════════════════════════════════════════════
   TAB 7 — OPTIONS
   ═══════════════════════════════════════════════════════════════════ */
const accentColours = [
  '#8b5cf6','#3b82f6','#22c55e','#ef4444',
  '#f59e0b','#ec4899','#06b6d4','#f97316',
];

function rOpts() {
  setHTML(`
    <div style="max-width:440px">
      <div class="sec" style="margin-top:0">Application</div>
      ${tog('quickmenu',  'Show quick access menu',            'low')}
      ${tog('autostart',  'Launch with Windows',               'low')}
      ${tog('autoupdate', 'Check for updates on startup',      'low')}

      <div class="sec">Language</div>
      <select class="inp" style="margin-bottom:4px">
        <option>English (UK)</option>
        <option>Türkçe</option>
        <option>Deutsch</option>
        <option>Français</option>
        <option>Español</option>
      </select>

      <div class="sec">Accent Colour</div>
      <div style="display:flex;gap:8px;flex-wrap:wrap;margin-bottom:4px">
        ${accentColours.map((c, i) =>
          `<div class="swatch${i === 0 ? ' active' : ''}" style="background:${c}" onclick="setAc('${c}', this)" title="${c}"></div>`
        ).join('')}
      </div>

      <div class="sec">Updates</div>
      <button class="btn p" onclick="checkUpdate()">Check for Updates</button>

      <div class="sec">Troubleshooting</div>
      <div style="display:flex;flex-direction:column;gap:6px">
        <button class="btn" onclick="st('Opening error logs...', null)">View Error Logs</button>
        <button class="btn" onclick="st('Repair started...', null)">Repair</button>
        <button class="btn d" onclick="st('All settings reset to defaults', true)">Reset to Defaults</button>
      </div>
    </div>
  `);
}

function setAc(c, el) {
  document.documentElement.style.setProperty('--ac', c);
  // Convert hex to RGB components for opacity usage
  const r = parseInt(c.slice(1,3), 16);
  const g = parseInt(c.slice(3,5), 16);
  const b = parseInt(c.slice(5,7), 16);
  document.documentElement.style.setProperty('--ac-rgb', `${r},${g},${b}`);
  document.documentElement.style.setProperty('--ac2', shadeColor(c, -15));
  document.querySelectorAll('.swatch').forEach(s => s.classList.remove('active'));
  el.classList.add('active');
  st('Accent colour updated', true);
}

function shadeColor(hex, pct) {
  const n = parseInt(hex.slice(1), 16);
  const amt = Math.round(2.55 * pct);
  const R = Math.min(255, Math.max(0, (n >> 16) + amt));
  const G = Math.min(255, Math.max(0, ((n >> 8) & 0xff) + amt));
  const B = Math.min(255, Math.max(0, (n & 0xff) + amt));
  return `#${((1<<24)+(R<<16)+(G<<8)+B).toString(16).slice(1)}`;
}

function checkUpdate() {
  st('Checking for updates...', null);
  setTimeout(() => st('You are on the latest version — v0.1-alpha', true), 2000);
}

/* ═══════════════════════════════════════════════════════════════════
   FOOTER
   ═══════════════════════════════════════════════════════════════════ */
async function backup() {
  st('Creating backup...', null);
  await API.backup();
  setTimeout(() => st('Registry backup created', true), 1500);
}

/* ═══════════════════════════════════════════════════════════════════
   BOOT
   ═══════════════════════════════════════════════════════════════════ */
document.addEventListener('DOMContentLoaded', () => {
  initMetrics();
  rWin();
});
