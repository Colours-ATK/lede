'use strict';
const API = '/cgi-bin/wifinic/api';
const S = {
	csrf: null, route: '', timer: null, interval: 3000,
	prev: null, prevAt: 0, hist: { eth: [], wl: [] },
	scanJob: null, connectJob: null, scanSel: null, timeSyncAt: 0
};

const $ = (s, r) => (r || document).querySelector(s);
const $$ = (s, r) => Array.from((r || document).querySelectorAll(s));
function esc(s) {
	return String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}
function fmtBytes(v) {
	if (v == null || isNaN(v)) return '-';
	const u = ['B', 'KB', 'MB', 'GB']; let i = 0; let x = v;
	while (x >= 1024 && i < 3) { x /= 1024; i++; }
	return x.toFixed(i === 0 ? 0 : 1) + ' ' + u[i];
}
function fmtRate(bps) { return bps == null || isNaN(bps) ? '-' : fmtBytes(bps) + '/s'; }
function fmtUptime(s) {
	s = Math.floor(s || 0);
	const d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60), ss = s % 60;
	return (d ? d + ' 天 ' : '') + String(h).padStart(2, '0') + ':' + String(m).padStart(2, '0') + ':' + String(ss).padStart(2, '0');
}
function fmtUnix(ts) {
	if (!ts) return '-';
	const d = new Date(ts * 1000);
	return d.toLocaleString();
}

async function rawFetch(url, init) {
	try { return await fetch(url, Object.assign({ credentials: 'same-origin' }, init || {})); }
	catch (e) { throw e; }
}
async function api(action, opts) {
	opts = opts || {};
	const method = opts.method || 'GET';
	let url = API + '?action=' + action;
	const init = { method, credentials: 'same-origin', headers: {} };
	if (method === 'POST') {
		if (opts.noCsrf !== true) {
			url += '&csrf=' + encodeURIComponent(S.csrf || '');
			init.headers['X-CSRF-Token'] = S.csrf || '';
		}
		init.headers['Content-Type'] = 'application/json';
		init.body = JSON.stringify(opts.body || {});
	}
	const r = await rawFetch(url, init);
	let j = null;
	try { j = await r.json(); } catch (e) { j = { ok: false, error: 'bad_response', message: 'HTTP ' + r.status }; }
	if (j && j.ok === false && j.error === 'auth') { showLogin('登录已过期，请重新登录'); throw new Error('auth'); }
	return j;
}

function maybeSyncTime(m) {
	if (!m || !m.now) return;
	const nowCli = Math.floor(Date.now() / 1000);
	if (Math.abs(nowCli - m.now) <= 5) return;
	const ms = Date.now();
	if (S.timeSyncAt && ms - S.timeSyncAt < 30000) return;
	S.timeSyncAt = ms;
	api('set_time', { method: 'POST', body: { t: nowCli } }).catch(() => {});
}

/* ---------- login ---------- */
function showLogin(msg) {
	$('#login').hidden = false;
	$('#login-msg').textContent = msg || '';
	$('#login-pw').value = '';
	$('#btn-logout').hidden = true;
	stopTimers();
}
function hideLogin() {
	$('#login').hidden = true;
	$('#btn-logout').hidden = false;
	api('metrics').then(r => { if (r && r.ok) maybeSyncTime(r.data); }).catch(() => {});
}
async function doLogin(pw) {
	const r = await rawFetch(API + '?action=login', {
		method: 'POST', headers: { 'Content-Type': 'application/json' },
		body: JSON.stringify({ password: pw })
	});
	let j = null;
	try { j = await r.json(); } catch (e) { j = { ok: false, error: 'bad_response' }; }
	if (j.ok) { S.csrf = j.data.csrf; hideLogin(); onRoute(); return; }
	const m = { auth: '密码错误', rate_limited: '失败次数过多，请 30 秒后再试' }[j.error] || (j.message || j.error || '登录失败');
	$('#login-msg').textContent = m;
}

/* ---------- router ---------- */
function stopTimers() { if (S.timer) { clearInterval(S.timer); S.timer = null; } clearTimeout(S.scanTimer); clearTimeout(S.connectTimer); }
function currentRoute() {
	let h = (location.hash || '#/dashboard').replace(/^#\//, '');
	if (h === 'wifi' || h === 'system') return h;
	return 'dashboard';
}
function onRoute() {
	const r = currentRoute();
	S.route = r;
	stopTimers();
	$$('#sidebar a').forEach(a => a.classList.toggle('active', a.getAttribute('href') === '#/' + r));
	if (r === 'wifi') renderWifi();
	else if (r === 'system') renderSystem();
	else renderDashboard();
}
window.addEventListener('hashchange', onRoute);

/* ---------- sparkline ---------- */
function sparkSvg(points) {
	const W = 100, H = 24, max = Math.max(1, ...points);
	const n = points.length;
	let pts = '';
	for (let i = 0; i < n; i++) {
		const x = n <= 1 ? W : (W * i / (n - 1));
		const y = H - 2 - ((points[i] / max) * (H - 4));
		pts += x.toFixed(1) + ',' + y.toFixed(1) + ' ';
	}
	return '<svg class="spark" viewBox="0 0 ' + W + ' ' + H + '" preserveAspectRatio="none"><polyline points="' + pts + '"/></svg>';
}

/* ---------- dashboard ---------- */
function card(id, title, body) {
	return '<div class="card" id="' + id + '"><div class="card-head"><span>' + esc(title) + '</span><span class="chev">▾</span></div><div class="card-body">' + body + '</div></div>';
}
function row(k, v, idv) {
	return '<tr><td>' + esc(k) + '</td><td' + (idv ? ' id="' + idv + '"' : '') + '>' + (idv ? esc(v) : v) + '</td></tr>';
}
function portsHtml() {
	let h = '';
	for (let i = 0; i < 4; i++) h += '<div class="port" id="port-' + i + '"><div class="pname">LAN' + (i + 1) + '</div><div class="plug"></div><div class="pspeed">-</div></div>';
	h += '<div class="port" id="port-4"><div class="pname">WAN</div><div class="plug"></div><div class="pspeed">-</div></div>';
	return h;
}
async function renderDashboard() {
	const v = $('#view');
	$('#refresh-bar').hidden = false;
	v.innerHTML =
		card('card-status', '状态', '<span id="badge" class="badge">-</span> <span id="badge-detail" class="muted"></span>') +
		card('card-system', '系统 / 硬件实时数据',
			'<table class="kv">' +
			row('主机名', '-', 'm-hostname') +
			row('型号', 'Phicomm K2P (MT7621AT + MT7615D DBDC)') +
			row('Flash', '16MB') +
			row('固件', '-', 'm-release') +
			row('设备时间', '-', 'm-time') +
			row('运行时间', '-', 'm-uptime') +
			row('CPU 负载 (1/5/15)', '-', 'm-load') +
			row('CPU 使用率', '-', 'm-cpu') +
			row('内存 (已用 / 总)', '-', 'm-mem') +
			'</table>') +
		card('card-ports', '以太网端口状态', '<div class="ports">' + portsHtml() + '</div>') +
		card('card-bw', '实时带宽',
			'<table class="kv">' +
			row('交换机 eth0.1 (↓/↑)', '-', 'm-eth') +
			row('无线上游 apclix0 (↓/↑)', '-', 'm-wl') +
			'</table>' +
			'<div class="grid2">' +
			'<div><div class="muted">交换机 eth0.1</div>' + '<div id="sp-eth">' + sparkSvg([0]) + '</div></div>' +
			'<div><div class="muted">无线上游 apclix0</div><div id="sp-wl">' + sparkSvg([0]) + '</div></div>' +
			'</div>') +
		card('card-link', '无线上游链路',
			'<table class="kv">' +
			row('SSID / BSSID', '-', 'w-ssid') +
			row('频段 / 信道', '-', 'w-ch') +
			row('PHY 速率', '-', 'w-rate') +
			row('Last TX / RX Rate', '-', 'w-mcs') +
			row('RSSI', '-', 'w-rssi') +
			row('Tx 成功 / 失败 PER', '-', 'w-tx') +
			row('链路健康', '-', 'w-health') +
			'</table>') +
		card('card-connect', '无线网络连接',
			'<div class="form-row"><button class="btn btn-primary" id="btn-scan">扫描</button><span id="scan-msg" class="muted"></span></div>' +
			'<div id="scan-table"></div>' +
			'<div id="connect-form" class="hidden">' +
			'<div class="form-row"><b id="sel-ssid"></b> <span id="sel-meta" class="muted"></span></div>' +
			'<div class="form-row" id="key-row"><label>密码</label><span class="pw-wrap"><input type="password" id="connect-key" placeholder="WiFi 密码" autocomplete="off">' +
			'<button type="button" id="btn-show-key" class="pw-toggle" title="显示密码" aria-label="显示密码">显示</button></span>' +
			'<button class="btn btn-primary" id="btn-connect">连接</button></div>' +
			'<div class="form-row hidden" id="btn-connect-open"><button class="btn btn-primary" id="btn-connect2">连接（开放网络）</button></div>' +
			'</div>' +
			'<p id="connect-msg" class="form-msg"></p>');
	$('#btn-scan').onclick = startScan;
	$('#btn-connect').onclick = doConnect;
	$('#btn-connect2').onclick = doConnect;
	$('#btn-show-key').onclick = () => {
		const k = $('#connect-key');
		const b = $('#btn-show-key');
		k.type = (k.type === 'password') ? 'text' : 'password';
		b.textContent = (k.type === 'password') ? '显示' : '隐藏';
		b.title = (k.type === 'password') ? '显示密码' : '隐藏密码';
		b.setAttribute('aria-label', b.title);
	};
	$('#btn-refresh').onclick = () => pollMetrics();
	$('#refresh-interval').value = String(S.interval);
	$('#refresh-interval').onchange = (e) => { S.interval = parseInt(e.target.value, 10) || 0; restartPoll(); };
	const si = await api('sysinfo').catch(() => null);
	if (si && si.ok) {
		const d = si.data;
		$('#m-hostname').textContent = d.hostname || '-';
		$('#m-release').textContent = d.release || '-';
		$('#brand-sub').textContent = d.hostname || 'K2P';
	}
	await pollMetrics();
	restartPoll();
}
function restartPoll() {
	if (S.timer) clearInterval(S.timer);
	S.timer = null;
	if (S.interval > 0) S.timer = setInterval(pollMetrics, S.interval);
}
function cpuPct(prev, cur) {
	if (!prev || !cur) return null;
	const sum = a => a.reduce((x, y) => x + y, 0);
	const pT = sum(prev), cT = sum(cur);
	const idle = (a) => (a[3] || 0) + (a[4] || 0);
	const dT = cT - pT, dI = idle(cur) - idle(prev);
	if (dT <= 0) return null;
	return Math.max(0, Math.min(100, (1 - dI / dT) * 100));
}
async function pollMetrics() {
	if (S.route !== 'dashboard') return;
	let r;
	try { r = await api('metrics'); } catch (e) { return; }
	if (!r || !r.ok) return;
	const m = r.data;
	maybeSyncTime(m);
	const now = Date.now();
	const prev = S.prev;
	const dt = prev ? (now - S.prevAt) / 1000 : 0;
	const rate = (n, key) => {
		if (!prev || !prev.net[n] || !m.net[n] || dt <= 0) return null;
		const cur = m.net[n][key], old = prev.net[n][key];
		return Math.max(0, (cur - old) / dt);
	};
	/* badge */
	const st = (m.daemon && m.daemon.state) ? m.daemon.state : 'unknown';
	const badge = $('#badge');
	let cls = 'badge', txt = st;
	if (st === 'CONNECTED') { cls += ' connected'; txt = '已连接'; }
	else if (st === 'FAILED') { cls = 'badge failed'; txt = '连接失败'; }
	else if (st === 'IDLE' || st === 'NO_NETWORK') { cls += ' config'; txt = '未连接'; }
	else if (st === 'STARTING' || st === 'SCANNING' || st === 'CONNECTING') { cls += ' transition'; txt = '连接中…'; }
	badge.className = cls;
	badge.textContent = txt;
	const detail = [];
	if (m.daemon && m.daemon.ssid) detail.push(m.daemon.ssid + (m.daemon.band ? ' (' + m.daemon.band + ')' : ''));
	if (m.daemon && m.daemon.error) detail.push(m.daemon.error);
	$('#badge-detail').textContent = detail.join(' · ');
	/* system */
	$('#m-time').textContent = fmtUnix(m.now);
	$('#m-uptime').textContent = fmtUptime(m.uptime);
	$('#m-load').textContent = m.load ? [m.load.l1, m.load.l5, m.load.l15].join(' / ') : '-';
	let cpuTxt = '-';
	if (prev && m.cpu && prev.cpu && m.cpu.total && prev.cpu.total) {
		const tot = cpuPct(prev.cpu.total, m.cpu.total);
		const cores = (m.cpu.cores || []).map((c, i) => {
			const p = prev.cpu.cores && prev.cpu.cores[i];
			const v = cpuPct(p, c);
			return v == null ? '-' : v.toFixed(0) + '%';
		}).join(' / ');
		cpuTxt = (tot == null ? '-' : tot.toFixed(0) + '%') + (cores ? '  [' + cores + ']' : '');
	}
	$('#m-cpu').textContent = cpuTxt;
	if (m.mem && m.mem.MemTotal) {
		const total = m.mem.MemTotal, avail = m.mem.MemAvailable != null ? m.mem.MemAvailable : m.mem.MemFree;
		const used = total - avail;
		$('#m-mem').textContent = fmtBytes(used * 1024) + ' / ' + fmtBytes(total * 1024) + ' (' + (used * 100 / total).toFixed(1) + '%)';
	}
	/* bandwidth */
	const er = rate('eth0.1', 'rx_b'), et = rate('eth0.1', 'tx_b');
	const wr = rate('apclix0', 'rx_b'), wt = rate('apclix0', 'tx_b');
	$('#m-eth').textContent = fmtRate(er) + '  /  ' + fmtRate(et);
	$('#m-wl').textContent = fmtRate(wr) + '  /  ' + fmtRate(wt);
	const pushHist = (k, v) => {
		if (v == null) return;
		S.hist[k].push(v);
		if (S.hist[k].length > 60) S.hist[k].shift();
	};
	pushHist('eth', (er || 0) + (et || 0));
	pushHist('wl', (wr || 0) + (wt || 0));
	$('#sp-eth').innerHTML = sparkSvg(S.hist.eth.length ? S.hist.eth : [0]);
	$('#sp-wl').innerHTML = sparkSvg(S.hist.wl.length ? S.hist.wl : [0]);
	/* ports */
	for (let i = 0; i < 5; i++) {
		const p = m.switch && m.switch[String(i)];
		const el = $('#port-' + i);
		if (!el) continue;
		el.classList.toggle('up', !!(p && p.link));
		const sp = el.querySelector('.pspeed');
		if (p && p.link) {
			let spd = (p.speed || '').replace('baseT', '');
			if (spd === '1000' || spd === '1000baseT') spd = '1000M';
			sp.textContent = (spd || '?') + (p.duplex === 'full' ? ' Full' : (p.duplex === 'half' ? ' Half' : ''));
		} else sp.textContent = 'Unplugged';
	}
	/* wireless link */
	const wl = m.wl || {};
	const wst = wl.stat || {};
	const parts = [];
	if (wl.essid) parts.push(wl.essid + (wl.bssid ? '  [' + wl.bssid + ']' : ''));
	$('#w-ssid').textContent = parts.length ? parts.join(' ') : (st === 'CONNECTED' ? '-' : '未连接');
	let chTxt = wl.channel || '-';
	if (wl.channel) {
		const mm = String(wl.channel).match(/^(\d+)\s*\(([^)]+)\)/);
		if (mm) {
			const n = parseInt(mm[1], 10);
			chTxt = (n <= 14 ? '2.4G' : '5G') + ' ch' + n + ' (' + mm[2] + ')';
		}
	}
	$('#w-ch').textContent = chTxt;
	$('#w-rate').textContent = wl.rate || '-';
	$('#w-mcs').textContent = [wst['Last TX Rate'] || '-', wst['Last RX Rate'] || '-'].join('  |  ');
	let rssi = wst.RSSI || wl.signal || '-';
	if (st !== 'CONNECTED' && st !== 'CONNECTING') rssi = '-';
	$('#w-rssi').textContent = rssi;
	$('#w-tx').textContent = (wst['Tx success'] != null ? wst['Tx success'] : '-') + ' / ' + (wst['Tx fail count'] || '-');
	$('#w-health').textContent = st === 'CONNECTED' ? '正常（四步握手已完成）' : (st === 'FAILED' ? '失败: ' + (m.daemon && m.daemon.error ? m.daemon.error : '') : '-');
	/* sysinfo release if missing */
	if ($('#m-release') && $('#m-release').textContent === '-') {
		api('sysinfo').then(si => { if (si && si.ok) $('#m-release').textContent = si.data.release || '-'; });
	}
	S.prev = m; S.prevAt = now;
}

/* scan & connect */
async function startScan() {
	if (S.scanJob) { clearTimeout(S.scanTimer); S.scanJob = null; }
	$('#scan-msg').textContent = '扫描中…（约 12–20 秒）';
	$('#scan-table').innerHTML = '';
	$('#connect-form').classList.add('hidden');
	const r = await api('scan_start', { method: 'POST', body: {} });
	if (!r.ok) { $('#scan-msg').textContent = '扫描失败: ' + (r.message || r.error); return; }
	S.scanJob = true;
	pollScan();
}
async function pollScan() {
	const r = await api('job&kind=scan');
	if (!r.ok) { $('#scan-msg').textContent = 'job 查询失败'; S.scanJob = null; return; }
	const j = r.data;
	if (j.running) { S.scanTimer = setTimeout(pollScan, 1500); return; }
	S.scanJob = null;
	if (j.rc !== 0 || !Array.isArray(j.result)) {
		$('#scan-msg').textContent = '扫描失败 rc=' + j.rc + (j.raw ? ' ' + j.raw : '');
		return;
	}
	const crd = await api('creds').catch(() => null);
	S.savedList = (crd && crd.ok) ? (crd.data || []) : [];
	S.savedSet = new Set(S.savedList.map(c => c.ssid));
	const list = j.result.slice().sort((a, b) => (b.sig || 0) - (a.sig || 0));
	list.sort((a, b) => ((savedCred(b) ? 1 : 0) - (savedCred(a) ? 1 : 0)));
	S.scanList = list;
	$('#scan-msg').textContent = '发现 ' + list.length + ' 个网络（已保存优先，其余按信号排序）';
	renderScanTable();
}
function savedCred(e) {
	const list = S.savedList || [];
	for (const c of list) {
		if (e.ssid && c.ssid === e.ssid) return c;
		if (!e.ssid && c.bssid && e.bssid && String(c.bssid).toLowerCase() === String(e.bssid).toLowerCase()) return c;
	}
	return null;
}
function renderScanTable() {
	const list = S.scanList || [];
	if (!list.length) { $('#scan-table').innerHTML = '<p class="muted">未发现网络</p>'; return; }
	let h = '<table class="list"><thead><tr><th>SSID</th><th>信号</th><th>频段</th><th>信道</th><th>加密</th><th></th></tr></thead><tbody>';
	list.forEach((e, i) => {
		const sc = savedCred(e);
		const saved = !!sc;
		const ssid = e.ssid || (sc ? sc.ssid + ' (隐藏)' : '(隐藏)');
		h += '<tr data-i="' + i + '"><td>' + esc(ssid) + (e.ssid ? '' : ' <span class="muted">' + esc(e.bssid) + '</span>') + (saved ? ' <span class="muted">(已保存)</span>' : '') + '</td><td>' + esc(e.sig) + '</td><td>' + esc(e.band) + '</td><td>' + esc(e.ch) + '</td><td>' + esc(e.sec) + '</td>' +
			'<td><button class="btn btn-pick' + (saved ? ' btn-primary' : '') + '" data-i="' + i + '">' + (saved ? '切换' : '选择') + '</button></td></tr>';
	});
	h += '</tbody></table>';
	$('#scan-table').innerHTML = h;
	$$('#scan-table .btn-pick').forEach(b => {
		b.onclick = () => {
			const idx = parseInt(b.getAttribute('data-i'), 10);
			const e = list[idx];
			const sc = savedCred(e);
			if (sc)
				quickSwitch(e, sc);
			else
				selectNetwork(e, idx);
		};
	});
}
async function quickSwitch(e, cred) {
	S.scanSel = e;
	S.switchCtx = e;
	S.switchCred = cred || null;
	$$('#scan-table tr').forEach(tr => tr.classList.remove('sel'));
	$('#connect-form').classList.add('hidden');
	$('#connect-msg').textContent = '正在切换到 ' + ((cred && cred.ssid) || e.ssid || '(隐藏 SSID)') + '…（约 20–75 秒）';
	$('#connect-msg').className = 'form-msg';
	$('#btn-connect').disabled = true; $('#btn-connect2').disabled = true;
	const r = await api('connect', { method: 'POST', body: { ssid: (cred ? cred.ssid : e.ssid), saved: true } });
	if (!r.ok) {
		S.switchCtx = null;
		S.switchCred = null;
		$('#connect-msg').textContent = '发起失败: ' + (r.message || r.error);
		$('#connect-msg').className = 'form-msg err';
		$('#btn-connect').disabled = false; $('#btn-connect2').disabled = false;
		return;
	}
	pollConnect();
}
function selectNetwork(e, idx) {
	S.scanSel = e;
	S.switchCtx = null;
	S.switchCred = null;
	$$('#scan-table tr').forEach(tr => tr.classList.toggle('sel', tr.getAttribute('data-i') === String(idx)));
	$('#connect-form').classList.remove('hidden');
	const saved = !!(S.savedSet && S.savedSet.has(e.ssid));
	$('#sel-ssid').textContent = e.ssid || '(隐藏 SSID)';
	$('#sel-meta').textContent = e.band + ' · ch' + e.ch + ' · ' + e.sec + ' · 信号 ' + e.sig + (saved ? ' · 已保存' : '');
	const open = /OPEN|NONE/i.test(e.sec || '');
	$('#key-row').classList.toggle('hidden', open);
	$('#btn-connect-open').classList.toggle('hidden', !open);
	$('#connect-key').value = '';
	$('#connect-key').placeholder = saved ? '留空使用已保存密码' : 'WiFi 密码';
	$('#connect-key').type = 'password';
	$('#btn-show-key').textContent = '显示';
	$('#btn-show-key').title = '显示密码';
	$('#btn-show-key').setAttribute('aria-label', '显示密码');
	$('#connect-msg').textContent = '';
	$('#connect-msg').className = 'form-msg';
}
async function doConnect() {
	if (!S.scanSel) return;
	S.switchCtx = null;
	S.switchCred = null;
	const e = S.scanSel;
	const key = $('#connect-key').value;
	const open = /OPEN|NONE/i.test(e.sec || '');
	const saved = !!(S.savedSet && S.savedSet.has(e.ssid));
	if (!open && !key && !saved) {
		$('#connect-msg').textContent = '请输入密码';
		$('#connect-msg').className = 'form-msg err';
		return;
	}
	const body = { ssid: e.ssid };
	if (open)
		body.key = '';
	else if (key === '' && saved)
		body.saved = true;
	else
		body.key = key;
	$('#connect-msg').textContent = '连接中…（约 30–75 秒）';
	$('#connect-msg').className = 'form-msg';
	$('#btn-connect').disabled = true; $('#btn-connect2').disabled = true;
	const r = await api('connect', { method: 'POST', body: body });
	if (!r.ok) {
		$('#connect-msg').textContent = '发起失败: ' + (r.message || r.error);
		$('#connect-msg').className = 'form-msg err';
		$('#btn-connect').disabled = false; $('#btn-connect2').disabled = false;
		return;
	}
	pollConnect();
}
async function pollConnect() {
	let r = null;
	try { r = await api('job&kind=connect'); } catch (e) { r = null; }
	if (!r || !r.ok) {
		if (r && r.error === 'auth') return;
		S.pollErr = (S.pollErr || 0) + 1;
		if (S.pollErr > 150) {
			S.pollErr = 0;
			$('#connect-msg').textContent = '连接状态查询超时';
			$('#connect-msg').className = 'form-msg err';
			$('#btn-connect').disabled = false; $('#btn-connect2').disabled = false;
			return;
		}
		S.connectTimer = setTimeout(pollConnect, 2000);
		return;
	}
	S.pollErr = 0;
	const j = r.data;
	if (j.running) { S.connectTimer = setTimeout(pollConnect, 2000); return; }
	$('#btn-connect').disabled = false; $('#btn-connect2').disabled = false;
	const res = j.result || {};
	if (j.rc === 0 && res.result === 'connected') {
		$('#connect-msg').textContent = '连接成功: ' + res.ssid + ' (' + res.band + ' ch' + res.channel + ', ' + res.encryption + ')';
		$('#connect-msg').className = 'form-msg ok';
		S.switchCtx = null;
		S.switchCred = null;
		if (S.scanList) {
			api('creds').then(cr => { if (cr && cr.ok) { S.savedList = cr.data || []; S.savedSet = new Set(S.savedList.map(c => c.ssid)); renderScanTable(); } }).catch(() => {});
		}
		pollMetrics();
	} else {
		const errMap = { auth_failed: '密码错误（认证失败）', connect_timeout: '连接超时（信号弱或 AP 无响应）', not_found: '未找到网络', unsupported_encryption: '不支持的加密方式', busy: '忙' };
		const e = res.error || (j.raw ? String(j.raw).slice(0, 120) : '') || ('rc=' + j.rc);
		const sw = S.switchCtx;
		const swc = S.switchCred;
		S.switchCtx = null;
		S.switchCred = null;
		if (sw && e === 'auth_failed') {
			const cred = swc || savedCred(sw);
			if (cred) {
				S.savedList = (S.savedList || []).filter(c => c.ssid !== cred.ssid);
				S.savedSet = new Set(S.savedList.map(c => c.ssid));
			}
			renderScanTable();
			const fe = (!sw.ssid && cred) ? Object.assign({}, sw, { ssid: cred.ssid }) : sw;
			selectNetwork(fe, -1);
			$('#connect-msg').textContent = '已保存的密码连接失败，请输入新密码';
			$('#connect-msg').className = 'form-msg err';
		} else {
			$('#connect-msg').textContent = '连接失败: ' + (errMap[e] || e);
			$('#connect-msg').className = 'form-msg err';
		}
		pollMetrics();
	}
}

/* ---------- wifi page ---------- */
async function renderWifi() {
	const v = $('#view');
	$('#refresh-bar').hidden = true;
	v.innerHTML = card('card-wifi-saved', '已保存网络', '<div id="wifi-saved">加载中…</div>') +
		card('card-wifi-radio', '高级参数（常用可改 + 其余只读）', '<div id="wifi-radio">加载中…</div>');
	await loadCreds();
	await loadRadio();
}
async function loadCreds() {
	const r = await api('creds').catch(() => null);
	const box = $('#wifi-saved');
	if (!r || !r.ok) { box.textContent = '加载失败'; return; }
	const list = r.data || [];
	let h = '';
	if (!list.length) h += '<p class="muted">暂无已保存网络</p>';
	else {
		h += '<table class="list"><thead><tr><th>SSID</th><th>自动连接</th><th>加密</th><th>最近成功</th><th></th></tr></thead><tbody>';
		list.forEach((c, i) => {
			const auto = (c.auto == null) ? 1 : c.auto;
			h += '<tr><td>' + esc(c.ssid) + (c.bssid ? ' <span class="muted">' + esc(c.bssid) + '</span>' : '') + '</td>' +
				'<td><input type="checkbox" class="chk-auto" data-i="' + i + '"' + (auto ? ' checked' : '') + '></td>' +
				'<td>' + esc(c.encryption) + '</td><td>' + esc(fmtUnix(c.last_ok)) + '</td>' +
				'<td><button class="btn btn-danger btn-forget" data-i="' + i + '">忘记</button></td></tr>';
		});
		h += '</tbody></table>';
	}
	h += '<div class="form-row" style="margin-top:8px"><input type="text" id="add-ssid" placeholder="网络名称 SSID" maxlength="32">' +
		'<input type="password" id="add-key" placeholder="密码（开放网络留空）" autocomplete="off">' +
		'<input type="text" id="add-bssid" placeholder="BSSID（隐藏网络匹配用，选填）" maxlength="17">' +
		'<button class="btn btn-primary" id="btn-add-net">手动添加</button></div><p class="form-msg" id="add-msg"></p>';
	box.innerHTML = h;
	$$('.chk-auto', box).forEach(cb => {
		cb.onchange = async () => {
			const c = list[parseInt(cb.getAttribute('data-i'), 10)];
			const rr = await api('cred_auto', { method: 'POST', body: { ssid: c.ssid, auto: cb.checked ? 1 : 0 } });
			if (rr.ok) loadCreds(); else { cb.checked = !cb.checked; alert('设置失败: ' + (rr.message || rr.error)); }
		};
	});
	$$('.btn-forget', box).forEach(b => {
		b.onclick = async () => {
			const c = list[parseInt(b.getAttribute('data-i'), 10)];
			if (!confirm('忘记 ' + c.ssid + '？')) return;
			const rr = await api('forget', { method: 'POST', body: { ssid: c.ssid } });
			if (rr.ok && rr.data.rc === 0) loadCreds(); else alert('忘记失败: ' + JSON.stringify(rr.data || rr.error));
		};
	});
	$('#btn-add-net', box).onclick = async () => {
		const ssid = $('#add-ssid', box).value.trim();
		const key = $('#add-key', box).value;
		const bssid = $('#add-bssid', box).value.trim().toLowerCase();
		const m = $('#add-msg', box);
		if (!ssid) { m.textContent = '请输入 SSID'; m.className = 'form-msg err'; return; }
		if (bssid && !/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(bssid)) { m.textContent = 'BSSID 格式应为 aa:bb:cc:dd:ee:ff'; m.className = 'form-msg err'; return; }
		const rr = await api('cred_add', { method: 'POST', body: { ssid: ssid, key: key, bssid: bssid } });
		if (rr.ok) { m.textContent = '已添加 ' + ssid; m.className = 'form-msg ok'; loadCreds(); }
		else { m.textContent = '添加失败: ' + (rr.message || rr.error); m.className = 'form-msg err'; }
	};
}
async function loadRadio() {
	const r = await api('radio_cfg').catch(() => null);
	const box = $('#wifi-radio');
	if (!r || !r.ok) { box.textContent = '加载失败'; return; }
	const d = r.data;
	const countries = ['CN', 'US', 'JP', 'DE', 'AU', 'GB'];
	let h = '<div class="grid2">';
	['ra0', 'rax0'].forEach(dev => {
		const o = d[dev] || {};
		const label = dev === 'ra0' ? '2.4G (ra0)' : '5G (rax0)';
		const curHm = o.ov_htmode || o.htmode || '';
		const curTp = o.ov_txpower || o.txpower || '';
		const curCo = o.ov_country || o.country || 'CN';
		h += '<div><b>' + label + '</b>' +
			'<div class="form-row"><label>htmode</label><select data-k="htmode" data-dev="' + dev + '">' +
			(o.htmode_opts || []).map(x => '<option' + (x === curHm ? ' selected' : '') + '>' + x + '</option>').join('') + '</select></div>' +
			'<div class="form-row"><label>txpower</label><input type="number" min="0" max="100" value="' + esc(curTp) + '" data-k="txpower" data-dev="' + dev + '"></div>' +
			'<div class="form-row"><label>country</label><select data-k="country" data-dev="' + dev + '">' +
			countries.map(x => '<option' + (x === curCo ? ' selected' : '') + '>' + x + '</option>').join('') + '</select></div>' +
			'<div class="form-row"><button class="btn btn-primary btn-apply-radio" data-dev="' + dev + '">应用（会短暂断链）</button><span class="form-msg" data-msg="' + dev + '"></span></div>' +
			'</div>';
	});
	h += '</div>';
	const ro = d.readonly || {};
	['2g', '5g'].forEach(band => {
		const t = ro[band] || {};
		const keys = Object.keys(t);
		h += '<div class="form-row"><b>' + (band === '2g' ? '2.4G 只读参数（dat）' : '5G 只读参数（dat）') + '</b></div>';
		if (!keys.length) h += '<p class="muted">（/tmp/profiles 不存在时无此项）</p>';
		else h += '<table class="kv">' + keys.map(k => '<tr><td>' + esc(k) + '</td><td>' + esc(t[k]) + '</td></tr>').join('') + '</table>';
	});
	box.innerHTML = h;
	$$('.btn-apply-radio', box).forEach(btn => {
		btn.onclick = async () => {
			const dev = btn.getAttribute('data-dev');
			const hm = box.querySelector('select[data-k="htmode"][data-dev="' + dev + '"]').value;
			const tp = box.querySelector('input[data-k="txpower"][data-dev="' + dev + '"]').value;
			const co = box.querySelector('select[data-k="country"][data-dev="' + dev + '"]').value;
			if (!confirm('应用 ' + dev + ' 参数并重启射频？STA 链路会短暂中断。')) return;
			const rr = await api('wifi_apply', { method: 'POST', body: { band: dev, htmode: hm, txpower: tp, country: co } });
			const msg = box.querySelector('[data-msg="' + dev + '"]');
			if (rr.ok) { msg.textContent = '已应用，射频重载中…'; msg.className = 'form-msg ok'; }
			else { msg.textContent = '失败: ' + (rr.message || rr.error); msg.className = 'form-msg err'; }
		};
	});
}

/* ---------- system page ---------- */
async function renderSystem() {
	const v = $('#view');
	$('#refresh-bar').hidden = true;
	v.innerHTML =
		card('card-sysinfo', '设备信息', '<table class="kv" id="sys-info"></table>') +
		card('card-hostname', '主机名', '<div class="form-row"><input type="text" id="hostname-in" maxlength="63"><button class="btn btn-primary" id="btn-hostname">保存</button><span class="form-msg" id="hostname-msg"></span></div>') +
		card('card-passwd', '后台密码', '<div class="form-row"><input type="password" id="pw-old" placeholder="当前密码" autocomplete="off"><input type="password" id="pw-new" placeholder="新密码（6-64 位）" autocomplete="off"><input type="password" id="pw-new2" placeholder="确认新密码" autocomplete="off"><button class="btn btn-primary" id="btn-pw">修改</button></div><p class="form-msg" id="pw-msg"></p>') +
		card('card-ssh', 'SSH', '<div id="ssh-box">加载中…</div>') +
		card('card-leds', '指示灯', '<div id="led-box"></div>') +
		card('card-logs', '日志', '<div class="form-row"><select id="log-type"><option value="syslog">系统日志 (logread)</option><option value="dmesg">内核日志 (dmesg)</option></select><select id="log-lines"><option>100</option><option selected>200</option><option>500</option></select><button class="btn" id="btn-log">刷新</button></div><pre class="log" id="log-pre">（点刷新加载）</pre>') +
		card('card-backup', '备份 / 升级（Breed 布局，不写 flash）', '<div class="form-row"><a class="btn btn-primary" href="' + API + '?action=backup" id="lnk-backup">导出配置备份 (.tar.gz)</a><span class="muted">包含 /etc/config/wifinic 及 sysupgrade.conf 列表</span></div>' +
			'<div class="form-row"><input type="file" id="upg-file"><button class="btn" id="btn-upg">上传并校验</button></div><p class="form-msg" id="upg-msg"></p>') +
		card('card-reboot', '重启', '<div class="form-row"><button class="btn btn-danger" id="btn-reboot">重启设备</button><span class="form-msg" id="reboot-msg"></span></div>');
	const si = await api('sysinfo').catch(() => null);
	if (si && si.ok) {
		const d = si.data;
		const rows = [['主机名', d.hostname], ['型号', d.model + ' (' + d.chipset + ')'], ['无线', d.wifi], ['Flash', d.flash], ['内核', d.kernel], ['固件', d.release], ['MAC', d.mac], ['运行时间', fmtUptime(d.uptime)]];
		$('#sys-info').innerHTML = rows.map(r => '<tr><td>' + esc(r[0]) + '</td><td>' + esc(r[1]) + '</td></tr>').join('');
		$('#hostname-in').value = d.hostname || '';
	}
	$('#btn-hostname').onclick = async () => {
		const h = $('#hostname-in').value.trim();
		const r = await api('set_hostname', { method: 'POST', body: { hostname: h } });
		$('#hostname-msg').textContent = r.ok ? '已保存' : ('失败: ' + (r.message || r.error));
		$('#hostname-msg').className = 'form-msg ' + (r.ok ? 'ok' : 'err');
	};
	$('#btn-pw').onclick = async () => {
		const o = $('#pw-old').value, n = $('#pw-new').value, n2 = $('#pw-new2').value;
		const msg = $('#pw-msg');
		if (n !== n2) { msg.textContent = '两次新密码不一致'; msg.className = 'form-msg err'; return; }
		if (n.length < 6) { msg.textContent = '新密码至少 6 位'; msg.className = 'form-msg err'; return; }
		const r = await api('set_password', { method: 'POST', body: { old: o, new: n } });
		if (r.ok) { msg.textContent = '密码已修改'; msg.className = 'form-msg ok'; $('#pw-old').value = ''; $('#pw-new').value = ''; $('#pw-new2').value = ''; }
		else { msg.textContent = '失败: ' + (r.message || r.error); msg.className = 'form-msg err'; }
	};
	loadSsh();
	loadLeds();
	$('#btn-log').onclick = loadLogs;
	$('#btn-upg').onclick = doUpgrade;
	$('#btn-reboot').onclick = () => doReboot($('#reboot-msg'));
}
async function loadSsh() {
	const r = await api('ssh_status').catch(() => null);
	const box = $('#ssh-box');
	if (!r || !r.ok) { box.textContent = '加载失败'; return; }
	const d = r.data;
	let h = '<div class="form-row"><label><input type="checkbox" id="ssh-en"' + (d.enabled ? ' checked' : '') + '> 启用 SSH（dropbear）</label><span class="muted">port ' + esc(d.port) + ' · ' + (d.running ? '运行中' : '未运行') + '</span></div>';
	h += '<div class="form-row"><b>授权公钥</b></div>';
	if (!d.keys.length) h += '<p class="muted">（无）</p>';
	else {
		h += '<table class="list"><tbody>';
		d.keys.forEach((k, i) => {
			const short = k.split(' ').slice(0, 2).join(' ');
			h += '<tr><td>' + esc(short) + ' …</td><td><button class="btn btn-danger btn-keydel" data-i="' + i + '">删除</button></td></tr>';
		});
		h += '</tbody></table>';
	}
	h += '<div class="form-row"><input type="text" id="ssh-newkey" placeholder="ssh-ed25519 AAAA... [comment]" style="flex:1"><button class="btn" id="btn-keyadd">添加公钥</button></div><p class="form-msg" id="ssh-msg"></p>';
	box.innerHTML = h;
	$('#ssh-en').onchange = async (e) => {
		const rr = await api('ssh_toggle', { method: 'POST', body: { enabled: e.target.checked } });
		loadSsh();
	};
	$$('.btn-keydel', box).forEach(b => {
		b.onclick = async () => {
			if (!confirm('删除该公钥？')) return;
			const rr = await api('ssh_key_del', { method: 'POST', body: { index: parseInt(b.getAttribute('data-i'), 10) } });
			if (rr.ok) loadSsh(); else alert('失败: ' + (rr.message || rr.error));
		};
	});
	$('#btn-keyadd').onclick = async () => {
		const k = $('#ssh-newkey').value.trim();
		const rr = await api('ssh_key_add', { method: 'POST', body: { key: k } });
		if (rr.ok) loadSsh();
		else { $('#ssh-msg').textContent = '失败: ' + (rr.message || rr.error); $('#ssh-msg').className = 'form-msg err'; }
	};
}
async function loadLeds() {
	const r = await api('leds').catch(() => null);
	const box = $('#led-box');
	if (!r || !r.ok) { box.textContent = '加载失败'; return; }
	const d = r.data;
	let h = '<div class="form-row">';
	[['blue', '蓝灯 (已连接/连接中闪烁)'], ['yellow', '黄灯 (未连接)'], ['red', '红灯 (认证失败)']].forEach(x => {
		h += '<label>' + esc(x[1]) + ' <select data-led="' + x[0] + '">' +
			[['status', '连接状态指示'], ['on', '常亮'], ['off', '熄灭']].map(o => '<option value="' + o[0] + '"' + (d[x[0]] === o[0] ? ' selected' : '') + '>' + o[1] + '</option>').join('') +
			'</select></label>';
	});
	h += '<button class="btn btn-primary" id="btn-led">应用</button><span class="form-msg" id="led-msg"></span></div>';
	box.innerHTML = h;
	$('#btn-led').onclick = async () => {
		const body = {};
		$$('select[data-led]', box).forEach(s => { body[s.getAttribute('data-led')] = s.value; });
		const rr = await api('led_set', { method: 'POST', body });
		$('#led-msg').textContent = rr.ok ? '已应用' : ('失败: ' + (rr.message || rr.error));
		$('#led-msg').className = 'form-msg ' + (rr.ok ? 'ok' : 'err');
	};
}
async function loadLogs() {
	const type = $('#log-type').value, n = $('#log-lines').value;
	const r = await api('logs&type=' + encodeURIComponent(type) + '&lines=' + encodeURIComponent(n)).catch(() => null);
	const pre = $('#log-pre');
	if (r && r.ok) pre.textContent = r.data.text || '（空）';
	else pre.textContent = '获取日志失败';
}
async function doUpgrade() {
	const f = $('#upg-file').files && $('#upg-file').files[0];
	const msg = $('#upg-msg');
	if (!f) { msg.textContent = '请选择固件文件'; msg.className = 'form-msg err'; return; }
	if (f.size > 16121856) { msg.textContent = '文件过大（> 16,121,856 字节）'; msg.className = 'form-msg err'; return; }
	msg.textContent = '上传校验中…'; msg.className = 'form-msg';
	try {
		const buf = await f.arrayBuffer();
		const r = await rawFetch(API + '?action=upgrade_check&csrf=' + encodeURIComponent(S.csrf || ''), {
			method: 'POST',
			headers: { 'Content-Type': 'application/octet-stream', 'X-CSRF-Token': S.csrf || '' },
			body: buf
		});
		const j = await r.json();
		if (j.ok) {
			msg.textContent = '已校验: ' + j.data.size + ' 字节, md5=' + j.data.md5 + ' —— 请使用 Breed（斐讯 0xA0000）刷入';
			msg.className = 'form-msg ok';
		} else { msg.textContent = '校验失败: ' + (j.message || j.error); msg.className = 'form-msg err'; }
	} catch (e) { msg.textContent = '上传失败: ' + e; msg.className = 'form-msg err'; }
}
async function doReboot(msgEl) {
	if (!confirm('确定重启设备？')) return;
	const r = await api('reboot', { method: 'POST', body: {} });
	if (r.ok) { if (msgEl) { msgEl.textContent = '正在重启…'; msgEl.className = 'form-msg ok'; } }
}

/* ---------- boot ---------- */
$('#login-form').addEventListener('submit', (e) => { e.preventDefault(); doLogin($('#login-pw').value); });
$('#btn-logout').onclick = async () => { try { await api('logout', { method: 'POST', body: {} }); } catch (e) {} location.reload(); };
$('#btn-top-reboot').onclick = () => doReboot(null);
(async function boot() {
	try {
		const r = await rawFetch(API + '?action=session');
		const j = await r.json();
		if (j.ok && j.data.authenticated) { S.csrf = j.data.csrf; hideLogin(); onRoute(); }
		else showLogin();
	} catch (e) { showLogin('无法连接设备'); }
})();
