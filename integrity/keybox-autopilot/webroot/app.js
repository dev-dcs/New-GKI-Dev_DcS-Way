// Keybox Autopilot WebUI. Talks to scripts/webui.sh through the KSU bridge.
const BIN = '/data/adb/modules/keybox_autopilot/scripts/webui.sh';
let toastTimer = null;

function shQuote(val) {
  return `'${String(val).replace(/'/g, "'\\''")}'`;
}

function exec(cmd, timeoutMs = 30000) {
  return new Promise((resolve, reject) => {
    if (typeof ksu === 'undefined' || !ksu.exec) {
      reject(new Error('no-bridge'));
      return;
    }
    const cb = 'kbcb_' + Date.now() + '_' + Math.random().toString(36).slice(2);
    const timer = setTimeout(() => {
      if (window[cb]) {
        delete window[cb];
        reject(new Error('command timed out'));
      }
    }, timeoutMs);
    window[cb] = (errno, stdout, stderr) => {
      clearTimeout(timer);
      delete window[cb];
      if (errno && Number(errno) !== 0) {
        reject(new Error((stderr || stdout || `exit ${errno}`).trim()));
        return;
      }
      resolve(stdout || '');
    };
    try {
      ksu.exec(cmd, '{}', cb);
    } catch (e) {
      clearTimeout(timer);
      delete window[cb];
      reject(e);
    }
  });
}

const call = (action, ...args) =>
  exec(
    ['sh', shQuote(BIN), shQuote(action), ...args.map(shQuote)].join(' '),
    action === 'sync' ? 60000 : 30000
  );

async function run(action, ...args) {
  const out = (await call(action, ...args)).trim();
  if (out.startsWith('ERR')) throw new Error(out.slice(3).trim() || 'failed');
  return out;
}

function fail(e) {
  toast(e.message === 'no-bridge' ? 'Open from your root manager' : 'error: ' + e.message);
}

function toast(msg) {
  const t = document.getElementById('toast');
  t.textContent = msg;
  t.classList.add('show');
  if (toastTimer) clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    t.classList.remove('show');
    toastTimer = null;
  }, 2200);
}

async function withBusy(btn, fn) {
  if (!btn || btn.disabled) return;
  btn.disabled = true;
  btn.setAttribute('aria-busy', 'true');
  try {
    await fn();
  } finally {
    btn.disabled = false;
    btn.removeAttribute('aria-busy');
  }
}

function renderTargets(csv) {
  const ul = document.getElementById('target-list');
  ul.innerHTML = '';
  (csv ? csv.split(',') : []).filter(Boolean).forEach(pkg => {
    const li = document.createElement('li');
    const label = document.createElement('span');
    label.textContent = pkg;
    li.appendChild(label);
    const del = document.createElement('button');
    del.type = 'button';
    del.textContent = '✕';
    del.className = 'del';
    del.setAttribute('aria-label', `Remove ${pkg}`);
    del.onclick = () => withBusy(del, async () => {
      try {
        await run('deltarget', pkg);
        toast('removed');
        await refresh();
      } catch (e) {
        fail(e);
      }
    });
    li.appendChild(del);
    ul.appendChild(li);
  });
  if (!ul.children.length) ul.innerHTML = '<li class="empty">no custom apps yet</li>';
}

async function refresh() {
  try {
    const raw = await call('state');
    const s = JSON.parse(raw.trim() || '{}');
    document.getElementById('st-keybox').textContent = s.keybox === 'yes' ? 'yes' : 'no';
    document.getElementById('st-backend').textContent = s.backend === 'yes' ? 'found' : 'missing';
    document.getElementById('st-last').textContent =
      s.last ? new Date(parseInt(s.last, 10) * 1000).toLocaleString() : 'never';
    document.getElementById('in-source').value = s.source || '';
    document.getElementById('in-refresh').value = s.refresh || '0';
    document.getElementById('in-recommended').checked = s.recommended === '1';
    renderTargets(s.targets || '');
    document.getElementById('log').textContent = (await call('log')).trim() || '(empty)';
  } catch (e) {
    fail(e);
  }
}

const btnSync = document.getElementById('btn-sync');
btnSync.onclick = () => withBusy(btnSync, async () => {
  try {
    toast('syncing...');
    await run('sync');
    toast('done');
    await refresh();
  } catch (e) {
    fail(e);
    await refresh();
  }
});

const btnSave = document.getElementById('btn-save');
btnSave.onclick = () => withBusy(btnSave, async () => {
  try {
    await run('set', 'SOURCE_URL', document.getElementById('in-source').value.trim());
    await run('set', 'REFRESH_HOURS', document.getElementById('in-refresh').value.trim() || '0');
    await run('set', 'APPLY_RECOMMENDED', document.getElementById('in-recommended').checked ? '1' : '0');
    toast('saved');
    await refresh();
  } catch (e) {
    fail(e);
  }
});

const btnAdd = document.getElementById('btn-add');
const inPkg = document.getElementById('in-pkg');
const addTarget = () => withBusy(btnAdd, async () => {
  const pkg = inPkg.value.trim();
  if (!pkg) return;
  try {
    await run('addtarget', pkg);
    inPkg.value = '';
    toast('added');
    await refresh();
  } catch (e) {
    fail(e);
  }
});
btnAdd.onclick = addTarget;
inPkg.addEventListener('keydown', e => {
  if (e.key === 'Enter') {
    e.preventDefault();
    addTarget();
  }
});

refresh();
