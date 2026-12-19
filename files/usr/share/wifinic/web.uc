// /usr/share/wifinic/web.uc — wifinic web API backend (pure ucode, no luci deps)
import * as fs from 'fs';
import { stdin } from 'fs';
import { cursor } from 'uci';
import {
	STATE_DIR, ensure_state_dir, run, safe_json, write_atomic,
	apply_leds, read_status, set_cred_auto, add_cred
} from '/usr/share/wifinic/lib.uc';

const SESS = STATE_DIR + '/web_sessions.json';
const FAILF = STATE_DIR + '/login_fail.json';
const MAX_UP = 16121856;
const MAX_BODY = 16384;

function param(name) {
	let q = getenv('QUERY_STRING');
	if (!q)
		return '';
	for (let kv in split(q, '&')) {
		let p = split(kv, '=');
		if (length(p) >= 1 && p[0] == name)
			return length(p) > 1 ? p[1] : '';
	}
	return '';
}

function tok() {
	return trim(run('cat /proc/sys/kernel/random/uuid'));
}

function out_json(o, status, extra) {
	print('Status: ' + (status ? status : '200 OK') + "\r\n");
	print("Content-Type: application/json\r\nCache-Control: no-store\r\n");
	if (extra)
		print(extra);
	print("\r\n");
	print(sprintf('%J', o), '\n');
}

function ok(data) {
	out_json({ ok: true, data: data });
}

function err(code, msg) {
	out_json({ ok: false, error: code, message: msg ? msg : code });
}

function fields(line) {
	let out = [];
	for (let t in split(trim(line), ' '))
		if (length(t) > 0)
			push(out, t);
	return out;
}

function unq(v) {
	if (length(v) >= 2 && substr(v, 0, 1) == '"' && substr(v, length(v) - 1) == '"')
		return substr(v, 1, length(v) - 2);
	return v;
}

function safe_arr(t) {
	if (!t)
		return [];
	let o = null;
	try {
		o = json(t);
	} catch (e) {
		return [];
	}
	return (type(o) == 'array') ? o : [];
}

function cookie_sid() {
	let h = getenv('HTTP_COOKIE');
	if (!h)
		return '';
	for (let part in split(h, ';')) {
		let p = trim(part);
		if (substr(p, 0, 6) == 'wfsid=')
			return substr(p, 6);
	}
	return '';
}

function load_sessions() {
	if (!fs.access(SESS))
		return {};
	return safe_json(fs.readfile(SESS));
}

function save_sessions(s) {
	ensure_state_dir();
	write_atomic(SESS, sprintf('%J', s));
}

function session_get() {
	let sid = cookie_sid();
	if (!sid)
		return null;
	let s = load_sessions();
	let e = s[sid];
	if (!e)
		return null;
	if (time() - int(e.ts) > 28800) {
		delete s[sid];
		save_sessions(s);
		return null;
	}
	return { sid: sid, csrf: e.csrf };
}

function fail_load() {
	if (!fs.access(FAILF))
		return {};
	return safe_json(fs.readfile(FAILF));
}

function login_blocked() {
	let f = fail_load();
	if (!f.ts)
		return false;
	let now = time();
	if (now - int(f.ts) > 600)
		return false;
	if (int(f.n) < 5)
		return false;
	return now - int(f.ts) < 30;
}

function fail_note() {
	let f = fail_load();
	let now = time();
	if (!f.ts || now - int(f.ts) > 600)
		f = { n: 0, ts: now };
	f.n = int(f.n) + 1;
	f.ts = now;
	write_atomic(FAILF, sprintf('%J', f));
}

function temp_secret(content) {
	ensure_state_dir();
	let f = STATE_DIR + '/sec.' + tok();
	system('umask 077; : > ' + f);
	fs.writefile(f, content + '\n');
	return f;
}

function check_pw(pw) {
	let f = temp_secret(pw);
	let rc = system('wifinic-auth check root < ' + f + ' >/dev/null 2>&1');
	system('rm -f ' + f);
	return rc == 0;
}

function set_pw(pw) {
	let f = temp_secret(pw);
	let rc = system('wifinic-auth set root < ' + f + ' >/dev/null 2>&1');
	system('rm -f ' + f);
	return rc == 0;
}

function read_body() {
	let cl = getenv('CONTENT_LENGTH');
	let n = cl ? int(cl) : 0;
	if (n <= 0 || n > MAX_BODY)
		return '';
	let buf = '';
	let left = n;
	while (left > 0) {
		let chunk = stdin.read(min(left, 65536));
		if (!chunk)
			break;
		buf = buf + chunk;
		left = left - length(chunk);
	}
	return buf;
}

function save_body_file(path, n) {
	let h = fs.open(path, 'w');
	if (!h)
		return -1;
	let left = n;
	while (left > 0) {
		let chunk = stdin.read(min(left, 65536));
		if (!chunk)
			break;
		h.write(chunk);
		left = left - length(chunk);
	}
	h.close();
	return n - left;
}

function shq(s) {
	let parts = split(s, "'");
	let out = "'" + parts[0];
	for (let i = 1; i < length(parts); i++)
		out = out + "'\\''" + parts[i];
	return out + "'";
}

function metrics() {
	let out = {};
	// cpu: [user, nice, sys, idle, iowait, irq, softirq, steal, guest, guest_nice]
	let stat = fs.readfile('/proc/stat');
	let cpu = { total: [], cores: [] };
	if (stat) {
		for (let line in split(stat, '\n')) {
			if (substr(line, 0, 4) != 'cpu ')
				continue;
			let f = fields(substr(line, 3));
			for (let i = 0; i < length(f) && i < 8; i++)
				push(cpu.total, int(f[i]));
		}
	}
	if (stat) {
		for (let line in split(stat, '\n')) {
			if (!match(line, /^cpu[0-9]/))
				continue;
			let sp = index(line, ' ');
			let f = fields(substr(line, sp));
			let arr = [];
			for (let i = 0; i < length(f) && i < 8; i++)
				push(arr, int(f[i]));
			push(cpu.cores, arr);
		}
	}
	out.cpu = cpu;
	// mem
	let mem = {};
	let mi = fs.readfile('/proc/meminfo');
	if (mi) {
		for (let line in split(mi, '\n')) {
			let f = fields(line);
			if (length(f) >= 2 && substr(f[0], length(f[0]) - 1) == ':')
				mem[substr(f[0], 0, length(f[0]) - 1)] = int(f[1]);
		}
	}
	out.mem = mem;
	// loadavg / uptime
	let la = fields(fs.readfile('/proc/loadavg') ? fs.readfile('/proc/loadavg') : '');
	let lo = { l1: 0, l5: 0, l15: 0 };
	if (length(la) >= 3) {
		lo.l1 = +la[0];
		lo.l5 = +la[1];
		lo.l15 = +la[2];
	}
	out.load = lo;
	let up = fields(fs.readfile('/proc/uptime') ? fs.readfile('/proc/uptime') : '');
	out.uptime = length(up) > 0 ? +up[0] : 0;
	out.now = time();
	// netdev
	let net = {};
	let nd = fs.readfile('/proc/net/dev');
	if (nd) {
		let want = { 'eth0.1': 1, 'br-lan': 1, 'apclix0': 1, 'apcli0': 1, 'eth0': 1 };
		for (let line in split(nd, '\n')) {
			let i = index(line, ':');
			if (i < 0)
				continue;
			let n = trim(substr(line, 0, i));
			if (!want[n])
				continue;
			let f = fields(substr(line, i + 1));
			if (length(f) < 16)
				continue;
			net[n] = { rx_b: int(f[0]), rx_p: int(f[1]), rx_e: int(f[2]), rx_d: int(f[3]),
				tx_b: int(f[8]), tx_p: int(f[9]), tx_e: int(f[10]), tx_d: int(f[11]) };
		}
	}
	out.net = net;
	// sysfs/if info
	let ifs = {};
	for (let n in [ 'eth0', 'eth0.1', 'apclix0', 'apcli0' ]) {
		let base = '/sys/class/net/' + n;
		let o = { present: fs.access(base) ? true : false };
		if (o.present) {
			let sp = trim(fs.readfile(base + '/speed'));
			o.speed = sp ? int(sp) : 0;
			o.duplex = trim(fs.readfile(base + '/duplex'));
			o.oper = trim(fs.readfile(base + '/operstate'));
		}
		ifs[n] = o;
	}
	out.ifs = ifs;
	// switch ports (per-port link query; full "swconfig dev switch0 show" dumps MIB and takes ~3s on MT7530)
	let ports = {};
	for (let pn in [ 0, 1, 2, 3, 4 ]) {
		let ln = run('timeout 2 swconfig dev switch0 port ' + pn + ' get link 2>/dev/null');
		let o = { link: false };
		if (index(ln, 'link:up') >= 0)
			o.link = true;
		for (let tk in fields(ln)) {
			if (index(tk, 'speed:') == 0) {
				o.speed = substr(tk, 6);
				o.link = true;
			}
			if (tk == 'full-duplex')
				o.duplex = 'full';
			if (tk == 'half-duplex')
				o.duplex = 'half';
		}
		ports[sprintf('%d', pn)] = o;
	}
	out.switch = ports;
	// wireless link
	let wl = { stat: {} };
	let iw = run('iwinfo apclix0 info 2>/dev/null');
	for (let line in split(iw ? iw : '', '\n')) {
		// iwinfo packs several keys per line: "apclix0   ESSID: ...", "Mode: Client  Channel: 149 (5.745 GHz)  HT Mode: ..."
		let ei = index(line, 'ESSID:');
		if (ei >= 0) {
			wl.essid = unq(trim(substr(line, ei + 6)));
			continue;
		}
		let ai = index(line, 'Access Point:');
		if (ai >= 0) {
			wl.bssid = trim(substr(line, ai + 13));
			continue;
		}
		let ci = index(line, 'Channel:');
		if (ci >= 0) {
			let crest = substr(line, ci + 8);
			let csp = index(crest, '  ');
			wl.channel = unq(trim(csp >= 0 ? substr(crest, 0, csp) : crest));
			continue;
		}
		let i = index(line, ':');
		if (i < 0)
			continue;
		let k = trim(substr(line, 0, i));
		let v = unq(trim(substr(line, i + 1)));
		if (k == 'Bit Rate')
			wl.rate = v;
		else if (k == 'Link Quality')
			wl.quality = v;
		else if (k == 'Signal')
			wl.signal = v;
		else if (k == 'Noise')
			wl.noise = v;
		else if (k == 'Tx-Power')
			wl.txpower = v;
	}
	let st = run('iwpriv apclix0 stat 2>/dev/null');
	for (let line in split(st ? st : '', '\n')) {
		let i = index(line, '=');
		if (i < 0)
			continue;
		let k = trim(substr(line, 0, i));
		let v = trim(substr(line, i + 1));
		if (length(k) > 0)
			wl.stat[k] = v;
	}
	out.wl = wl;
	// daemon
	out.daemon = read_status();
	return out;
}

function sysinfo() {
	let out = {};
	let c = cursor();
	c.load('system');
	let hn = c.get('system', '@system[0]', 'hostname');
	out.hostname = hn ? hn : trim(fs.readfile('/proc/sys/kernel/hostname'));
	out.kernel = trim(run('uname -r'));
	out.model = 'Phicomm K2P';
	out.chipset = 'MT7621AT';
	out.wifi = 'MT7615D DBDC';
	out.flash = '16MB';
	let mac = trim(fs.readfile('/sys/class/net/eth0/address'));
	out.mac = mac;
	let rel = trim(run('. /etc/openwrt_release 2>/dev/null; echo "$DISTRIB_DESCRIPTION $DISTRIB_RELEASE"'));
	out.release = rel;
	let up = fields(fs.readfile('/proc/uptime') ? fs.readfile('/proc/uptime') : '');
	out.uptime = length(up) > 0 ? +up[0] : 0;
	out.now = time();
	return out;
}

function job_base(kind) {
	return STATE_DIR + '/job_' + kind;
}

function job_status(kind) {
	let b = job_base(kind);
	if (!fs.access(b + '.json'))
		return { running: false, none: true };
	let j = safe_json(fs.readfile(b + '.json'));
	if (!j.started)
		return { running: false, none: true };
	if (fs.access(b + '.rc')) {
		let rc = int(trim(fs.readfile(b + '.rc')));
		let out = fs.access(b + '.out') ? fs.readfile(b + '.out') : '';
		let parsed = null;
		let isj = false;
		try {
			parsed = json(trim(out));
			isj = (type(parsed) == 'object' || type(parsed) == 'array');
		} catch (e) {
			isj = false;
		}
		let r = { running: false, rc: rc };
		if (isj)
			r.result = parsed;
		else
			r.raw = out;
		return r;
	}
	if (time() - int(j.started) > 180)
		return { running: false, rc: -1, error: 'job_stale' };
	return { running: true, started: j.started };
}

function job_start(kind, cmd) {
	ensure_state_dir();
	let b = job_base(kind);
	system('rm -f ' + b + '.json ' + b + '.out ' + b + '.rc');
	write_atomic(b + '.json', sprintf('%J', { running: true, started: time() }));
	system('(' + cmd + ' > ' + b + '.out 2>&1; echo $? > ' + b + '.rc) &');
}

function leds_view() {
	let out = { blue: 'status', yellow: 'status', red: 'status' };
	let c = cursor();
	if (c.load('wifinic')) {
		c.foreach('wifinic', 'led', (s) => {
			if (s.blue)
				out.blue = s.blue;
			if (s.yellow)
				out.yellow = s.yellow;
			if (s.red)
				out.red = s.red;
		});
	}
	return out;
}

function radio_cfg() {
	let out = {};
	let wc = cursor();
	wc.load('wireless');
	let fc = cursor();
	fc.load('wifinic');
	for (let dev in [ 'ra0', 'rax0' ]) {
		let o = {};
		let v;
		v = wc.get('wireless', dev, 'htmode'); o.htmode = v ? v : '';
		v = wc.get('wireless', dev, 'txpower'); o.txpower = v ? v : '';
		v = wc.get('wireless', dev, 'country'); o.country = v ? v : '';
		v = fc.get('wifinic', dev, 'htmode'); o.ov_htmode = v ? v : '';
		v = fc.get('wifinic', dev, 'txpower'); o.ov_txpower = v ? v : '';
		v = fc.get('wifinic', dev, 'country'); o.ov_country = v ? v : '';
		o.htmode_opts = (dev == 'ra0') ? [ 'HT20', 'HT40' ] : [ 'VHT20', 'VHT40', 'VHT80' ];
		out[dev] = o;
	}
	let ro = {};
	for (let band in [ '2g', '5g' ]) {
		let d = {};
		let t = fs.readfile('/tmp/profiles/mt_dbdc_' + band + '.dat');
		if (t) {
			for (let line in split(t, '\n')) {
				let i = index(line, '=');
				if (i < 0)
					continue;
				let k = substr(line, 0, i);
				if (k == 'HT_LDPC' || k == 'VHT_LDPC' || k == 'HT_GI' || k == 'VHT_SGI' || k == 'HT_STBC' || k == 'VHT_STBC' || k == 'HT_BAWinSize' || k == 'EDCCA' || k == 'WmmCapable' || k == 'TxBurst' || k == 'HT_BW' || k == 'VHT_BW' || k == 'HT_BSSCoexistence' || k == 'CountryCode' || k == 'CountryRegion' || k == 'CountryRegionABand')
					d[k] = substr(line, i + 1);
			}
		}
		ro[band] = d;
	}
	out.readonly = ro;
	return out;
}

function ssh_view() {
	let enabled = system('/etc/init.d/dropbear enabled') == 0;
	let running = length(trim(run('pidof dropbear'))) > 0;
	let port = trim(run('uci -q get dropbear.@dropbear[0].Port 2>/dev/null'));
	let keys = [];
	let kf = '/etc/dropbear/authorized_keys';
	if (fs.access(kf)) {
		for (let l in split(fs.readfile(kf), '\n')) {
			let t = trim(l);
			if (t)
				push(keys, t);
		}
	}
	return { enabled: enabled, running: running, port: port ? port : '22', keys: keys };
}

export function handle() {
	let method = getenv('REQUEST_METHOD') ? getenv('REQUEST_METHOD') : 'GET';
	let action = param('action');
	if (action == '') {
		err('bad_request', 'missing action');
		return;
	}
	let sess = session_get();

	// public: ping / session / login
	if (action == 'ping') {
		ok({ name: 'wifinic', version: 'm3' });
		return;
	}
	if (action == 'session') {
		ok({ authenticated: sess ? true : false, csrf: sess ? sess.csrf : null });
		return;
	}
	if (action == 'login' && method == 'POST') {
		let req = safe_json(read_body());
		let pw = req.password ? req.password : '';
		if (!pw) {
			err('bad_request', 'missing password');
			return;
		}
		if (login_blocked()) {
			err('rate_limited', 'too many attempts, wait 30s');
			return;
		}
		if (!check_pw(pw)) {
			fail_note();
			err('auth', 'wrong password');
			return;
		}
		let sid = tok();
		let csrf = tok();
		let s = load_sessions();
		s[sid] = { ts: time(), csrf: csrf };
		save_sessions(s);
		system('rm -f ' + FAILF);
		out_json({ ok: true, data: { csrf: csrf } }, '200 OK',
			'Set-Cookie: wfsid=' + sid + '; Path=/; HttpOnly; SameSite=Strict\r\n');
		return;
	}

	if (!sess) {
		err('auth', 'login required');
		return;
	}
	if (method == 'POST') {
		let tokv = getenv('HTTP_X_CSRF_TOKEN');
		// uhttpd CGI only forwards whitelisted headers (no X-*): frontend also sends token as ?csrf=
		if (!tokv)
			tokv = param('csrf');
		if (!tokv || tokv != sess.csrf) {
			err('csrf', 'bad csrf token');
			return;
		}
	}

	// GET actions
	if (method != 'POST') {
		if (action == 'metrics') {
			ok(metrics());
			return;
		}
		if (action == 'sysinfo') {
			ok(sysinfo());
			return;
		}
		if (action == 'wifi_status') {
			ok({ status: safe_json(run('wifinic status --json 2>/dev/null')) });
			return;
		}
		if (action == 'creds') {
			ok(safe_arr(trim(run('wifinic list --json 2>/dev/null'))));
			return;
		}
		if (action == 'job') {
			let kind = param('kind');
			if (kind != 'scan' && kind != 'connect') {
				err('bad_request', 'bad kind');
				return;
			}
			ok(job_status(kind));
			return;
		}
		if (action == 'ssh_status') {
			ok(ssh_view());
			return;
		}
		if (action == 'logs') {
			let cl = param('lines');
			let n = cl ? int(cl) : 200;
			if (n <= 0 || n > 500)
				n = 200;
			let typ = param('type');
			let cmd = (typ == 'dmesg') ? ('dmesg | tail -n ' + n) : ('logread | tail -n ' + n);
			ok({ text: run(cmd), lines: n });
			return;
		}
		if (action == 'leds') {
			ok(leds_view());
			return;
		}
		if (action == 'radio_cfg') {
			ok(radio_cfg());
			return;
		}
		if (action == 'backup') {
			let f = '/tmp/wifinic-backup.tar.gz';
			system('rm -f ' + f + '; sysupgrade -b ' + f + ' >/dev/null 2>&1');
			if (!fs.access(f)) {
				err('internal', 'backup failed');
				return;
			}
			let blob = fs.readfile(f);
			if (!blob) {
				system('rm -f ' + f);
				err('internal', 'backup read failed');
				return;
			}
			let sz = length(blob);
			print("Status: 200 OK\r\nContent-Type: application/gzip\r\nContent-Disposition: attachment; filename=wifinic-backup.tar.gz\r\nContent-Length: " + sz + "\r\n\r\n");
			print(blob);
			system('rm -f ' + f);
			return;
		}
		if (action == 'logout') {
			if (sess) {
				let s = load_sessions();
				delete s[sess.sid];
				save_sessions(s);
			}
			out_json({ ok: true, data: { logged_out: true } }, '200 OK',
				'Set-Cookie: wfsid=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict\r\n');
			return;
		}
		err('bad_request', 'unknown action');
		return;
	}

	// POST raw upload
	if (action == 'upgrade_check') {
		let cl = getenv('CONTENT_LENGTH');
		let n = cl ? int(cl) : 0;
		if (n <= 0 || n > MAX_UP) {
			err('bad_request', 'empty or too large (max 16121856)');
			return;
		}
		let f = '/tmp/wifinic-upgrade.bin';
		let got = save_body_file(f, n);
		if (got != n) {
			system('rm -f ' + f);
			err('bad_request', 'upload incomplete');
			return;
		}
		let magic = trim(run("hexdump -n 4 -e '4/1 \"%02x\"' " + f + ' 2>/dev/null'));
		if (magic != '27051956' && magic != '68737173') {
			system('rm -f ' + f);
			err('bad_request', 'not a firmware image (bad magic)');
			return;
		}
		let md5 = trim(run('md5sum ' + f + ' 2>/dev/null'));
		if (length(md5) > 32)
			md5 = substr(md5, 0, 32);
		system('rm -f ' + f);
		ok({ size: n, md5: md5, accepted: true, next: 'Breed (Phicomm 0xA0000)' });
		return;
	}

	let req = safe_json(read_body());

	if (action == 'logout') {
		let s = load_sessions();
		delete s[sess.sid];
		save_sessions(s);
		out_json({ ok: true, data: { logged_out: true } }, '200 OK',
			'Set-Cookie: wfsid=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict\r\n');
		return;
	}
	if (action == 'scan_start') {
		if (job_status('scan').running || job_status('connect').running) {
			err('busy', 'job already running');
			return;
		}
		job_start('scan', 'wifinic scan --json');
		ok({ started: true });
		return;
	}
	if (action == 'connect') {
		let ssid = req.ssid ? trim(req.ssid) : '';
		let key = req.key ? req.key : '';
		if (!ssid) {
			err('bad_request', 'missing ssid');
			return;
		}
		if (job_status('scan').running || job_status('connect').running) {
			err('busy', 'job already running');
			return;
		}
		if (req.saved && !key) {
			job_start('connect', 'wifinic connect ' + shq(ssid) + ' --saved --json');
			ok({ started: true });
			return;
		}
		let kf = STATE_DIR + '/key.' + tok();
		system('umask 077; : > ' + kf);
		fs.writefile(kf, key + '\n');
		job_start('connect', 'wifinic connect ' + shq(ssid) + ' --key-file ' + kf + ' --json');
		ok({ started: true });
		return;
	}
	if (action == 'forget') {
		let ssid = req.ssid ? trim(req.ssid) : '';
		if (!ssid) {
			err('bad_request', 'missing ssid');
			return;
		}
		let tf = STATE_DIR + '/forget.out';
		let rc = system('wifinic forget ' + shq(ssid) + ' --json > ' + tf + ' 2>&1');
		let out = fs.access(tf) ? trim(fs.readfile(tf)) : '';
		system('rm -f ' + tf);
		ok({ rc: rc, result: safe_json(out) });
		return;
	}
	if (action == 'cred_auto') {
		let ssid = req.ssid ? trim(req.ssid) : '';
		if (!ssid) {
			err('bad_request', 'missing ssid');
			return;
		}
		let av = req.auto;
		let on = (av == true || av == 1 || av == '1') ? 1 : 0;
		if (!set_cred_auto(ssid, on)) {
			err('not_found', 'no such network');
			return;
		}
		ok({ ssid: ssid, auto: on });
		return;
	}
	if (action == 'cred_add') {
		let ssid = req.ssid ? trim(req.ssid) : '';
		let key = req.key ? req.key : '';
		let bssid = req.bssid ? trim(req.bssid) : '';
		if (!ssid) {
			err('bad_request', 'missing ssid');
			return;
		}
		if (bssid != '' && !match(bssid, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/)) {
			err('bad_request', 'bad bssid (lowercase aa:bb:cc:dd:ee:ff)');
			return;
		}
		let enc = key ? 'psk2' : 'none';
		if (!add_cred(ssid, key, enc, bssid)) {
			err('internal', 'save failed');
			return;
		}
		ok({ ssid: ssid, bssid: bssid, encryption: enc });
		return;
	}
	if (action == 'wifi_apply') {
		let band = req.band ? req.band : '';
		if (band != 'ra0' && band != 'rax0') {
			err('bad_request', 'bad band');
			return;
		}
		let sets = '';
		let wsets = '';
		if (req.htmode) {
			let hm = req.htmode;
			let okv = false;
			if (band == 'ra0')
				okv = (hm == 'HT20' || hm == 'HT40');
			else
				okv = (hm == 'HT20' || hm == 'HT40' || hm == 'VHT20' || hm == 'VHT40' || hm == 'VHT80');
			if (!okv) {
				err('bad_request', 'bad htmode');
				return;
			}
			sets = sets + "uci -q set wifinic." + band + ".htmode='" + hm + "'; ";
			wsets = wsets + "uci -q set wireless." + band + ".htmode='" + hm + "'; ";
		}
		if (req.txpower != null && sprintf('%s', req.txpower) != '') {
			let tps = sprintf('%s', req.txpower);
			if (!match(tps, /^[0-9]{1,3}$/)) {
				err('bad_request', 'bad txpower');
				return;
			}
			let tp = int(tps);
			if (tp < 0 || tp > 100) {
				err('bad_request', 'bad txpower');
				return;
			}
			sets = sets + "uci -q set wifinic." + band + ".txpower='" + tp + "'; ";
			wsets = wsets + "uci -q set wireless." + band + ".txpower='" + tp + "'; ";
		}
		if (req.country) {
			if (!match(req.country, /^[A-Z]{2}$/)) {
				err('bad_request', 'bad country');
				return;
			}
			sets = sets + "uci -q set wifinic." + band + ".country='" + req.country + "'; ";
			wsets = wsets + "uci -q set wireless." + band + ".country='" + req.country + "'; ";
		}
		if (sets == '') {
			err('bad_request', 'nothing to set');
			return;
		}
		system("uci -q set wifinic." + band + "=radio; " + sets + "uci -q commit wifinic; " + wsets + "uci -q commit wireless");
		system('(sleep 1; wifi reload) >/dev/null 2>&1 &');
		ok({ applied: true, note: 'wifi reloading; link will drop briefly' });
		return;
	}
	if (action == 'set_hostname') {
		let h = req.hostname ? trim(req.hostname) : '';
		if (!match(h, /^[A-Za-z0-9][A-Za-z0-9-]{0,62}$/)) {
			err('bad_request', 'bad hostname');
			return;
		}
		system("uci -q set system.@system[0].hostname='" + h + "'; uci -q commit system; echo " + h + " > /proc/sys/kernel/hostname");
		ok({ hostname: h });
		return;
	}
	if (action == 'set_password') {
		let oldp = req.old ? req.old : '';
		let newp = req.new ? req.new : '';
		if (!oldp || !newp) {
			err('bad_request', 'missing old/new');
			return;
		}
		if (length(newp) < 6 || length(newp) > 64) {
			err('bad_request', 'new password length 6-64');
			return;
		}
		if (!check_pw(oldp)) {
			err('wrong_password', 'wrong old password');
			return;
		}
		if (!set_pw(newp)) {
			err('internal', 'set password failed');
			return;
		}
		ok({ changed: true });
		return;
	}
	if (action == 'ssh_toggle') {
		let ev = req.enabled;
		let en;
		if (type(ev) == 'bool')
			en = ev;
		else if (type(ev) == 'int' && (ev == 0 || ev == 1))
			en = (ev == 1);
		else if (type(ev) == 'string' && (ev == '0' || ev == '1'))
			en = (ev == '1');
		else {
			err('bad_request', 'bad enabled');
			return;
		}
		if (en)
			system('/etc/init.d/dropbear enable >/dev/null 2>&1; /etc/init.d/dropbear start >/dev/null 2>&1');
		else
			system('/etc/init.d/dropbear disable >/dev/null 2>&1; /etc/init.d/dropbear stop >/dev/null 2>&1');
		ok(ssh_view());
		return;
	}
	if (action == 'ssh_key_add') {
		let k = req.key ? trim(req.key) : '';
		if (!match(k, /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521) [A-Za-z0-9+\/=]+( [^\r\n]*)?$/)) {
			err('bad_request', 'bad key');
			return;
		}
		let kf = '/etc/dropbear/authorized_keys';
		let lines = [];
		if (fs.access(kf)) {
			for (let l in split(fs.readfile(kf), '\n')) {
				let t = trim(l);
				if (t)
					push(lines, t);
			}
		}
		for (let l in lines) {
			if (l == k) {
				ok({ added: false, duplicate: true });
				return;
			}
		}
		if (length(lines) >= 8) {
			err('bad_request', 'max 8 keys');
			return;
		}
		push(lines, k);
		let s = '';
		for (let l in lines)
			s = s + l + '\n';
		system('umask 077; : > ' + kf);
		fs.writefile(kf, s);
		ok({ added: true, count: length(lines) });
		return;
	}
	if (action == 'ssh_key_del') {
		let ri = req.index;
		let idx = -1;
		if (type(ri) == 'int')
			idx = ri;
		else if (type(ri) == 'string' && match(ri, /^[0-9]{1,3}$/))
			idx = int(ri);
		let kf = '/etc/dropbear/authorized_keys';
		let lines = [];
		if (fs.access(kf)) {
			for (let l in split(fs.readfile(kf), '\n')) {
				let t = trim(l);
				if (t)
					push(lines, t);
			}
		}
		if (idx < 0 || idx >= length(lines)) {
			err('bad_request', 'bad index');
			return;
		}
		let nl = [];
		for (let i = 0; i < length(lines); i++) {
			if (i != idx)
				push(nl, lines[i]);
		}
		let s = '';
		for (let l in nl)
			s = s + l + '\n';
		system('umask 077; : > ' + kf);
		fs.writefile(kf, s);
		ok({ deleted: true, count: length(nl) });
		return;
	}
	if (action == 'led_set') {
		let v = { blue: req.blue ? req.blue : '', yellow: req.yellow ? req.yellow : '', red: req.red ? req.red : '' };
		for (let k, val in v) {
			if (val != 'status' && val != 'on' && val != 'off') {
				err('bad_request', 'bad led mode');
				return;
			}
		}
		system("uci -q set wifinic.led=led; uci -q set wifinic.led.blue='" + v.blue + "'; uci -q set wifinic.led.yellow='" + v.yellow + "'; uci -q set wifinic.led.red='" + v.red + "'; uci -q commit wifinic");
		let stt = read_status();
		apply_leds(stt.state ? stt.state : '', stt.error ? stt.error : '');
		ok(v);
		return;
	}
	if (action == 'set_time') {
		let t = req.t;
		if (type(t) != 'int')
			t = -1;
		if (t < 1577836800 || t > 2524608000) {
			err('bad_request', 'bad time');
			return;
		}
		system('date -s @' + t + ' >/dev/null 2>&1');
		system('touch /etc/wifinic.time 2>/dev/null');
		ok({ now: time() });
		return;
	}
	if (action == 'reboot') {
		system('(sleep 1; reboot) >/dev/null 2>&1 &');
		ok({ rebooting: true });
		return;
	}
	err('bad_request', 'unknown action');
}
