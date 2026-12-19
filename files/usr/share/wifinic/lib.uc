// /usr/share/wifinic/lib.uc — shared helpers for wifinic CLI & wifinicd
import { cursor } from 'uci';
import * as fs from 'fs';
import { openlog, syslog, LOG_PID, LOG_DAEMON, LOG_INFO, LOG_WARNING, LOG_ERR } from 'log';

export const STATE_DIR = '/var/run/wifinic';
export const AUTHFAIL_COOLDOWN = 300;
export const USER_SUPPRESS = 60;

export function log_msg(prio, msg) {
	openlog('wifinic', LOG_PID, LOG_DAEMON);
	syslog(prio, msg);
}

export function run(cmd) {
	let h = fs.popen(cmd + ' 2>&1');
	if (!h)
		return '';
	let out = h.read('all');
	h.close();
	return out;
}

export function safe_json(t) {
	if (!t)
		return {};
	let o = null;
	try {
		o = json(t);
	} catch (e) {
		return {};
	}
	return (type(o) == 'object') ? o : {};
}

export function write_atomic(path, data) {
	let tmp = path + '.tmp';
	fs.writefile(tmp, data);
	system('mv -f ' + tmp + ' ' + path);
}

export function ensure_state_dir() {
	system('mkdir -p ' + STATE_DIR);
}

export function apply_rps() {
	for (let d in [ 'rax0', 'apclix0', 'ra0', 'apcli0' ]) {
		let p = '/sys/class/net/' + d + '/queues/rx-0/rps_cpus';
		if (fs.access(p) && trim(fs.readfile(p)) != 'c')
			system('echo c > ' + p + ' 2>/dev/null');
	}
	let e = '/sys/class/net/eth0/queues/rx-0/rps_cpus';
	if (fs.access(e) && trim(fs.readfile(e)) != '8')
		system('echo 8 > ' + e + ' 2>/dev/null');
}

export function is_associated(ifname) {
	let o = run('iwconfig ' + ifname);
	if (index(o, 'Not-Associated') >= 0)
		return false;
	if (index(o, 'ESSID:""') >= 0)
		return false;
	return index(o, 'ESSID:') >= 0;
}

export function apcli_for(dev) {
	return (dev == 'rax0') ? 'apclix0' : 'apcli0';
}

export function enc_from_security(sec) {
	let s = uc(sec);
	let has2 = index(s, 'WPA2PSK') >= 0;
	let has1 = index(s, 'WPAPSK') >= 0;
	if (!has1 && !has2) {
		if (index(s, 'OPEN') >= 0 || index(s, 'NONE') >= 0)
			return 'none';
		return null;
	}
	let enc = (has1 && has2) ? 'psk-mixed' : (has2 ? 'psk2' : 'psk');
	if (index(s, 'TKIP') >= 0 && index(s, 'AES') < 0 && index(s, 'CCMP') < 0)
		enc = enc + '+tkip';
	return enc;
}

export function parse_survey(out, band) {
	let res = [];
	for (let line in split(out, '\n')) {
		if (length(line) < 100)
			continue;
		let no = trim(substr(line, 0, 4));
		if (!match(no, /^[0-9]+$/))
			continue;
		let ch = int(trim(substr(line, 4, 4)));
		let bssid = trim(substr(line, 41, 20));
		if (ch <= 0 || length(bssid) == 0)
			continue;
		push(res, {
			band: band,
			ch: ch,
			ssid: trim(substr(line, 8, 33)),
			bssid: bssid,
			sec: trim(substr(line, 61, 23)),
			sig: int(trim(substr(line, 84, 9)))
		});
	}
	return res;
}

export function scan_band(dev, band) {
	system('ifconfig ' + dev + ' up >/dev/null 2>&1');
	system('timeout 10 iwpriv ' + dev + ' set SiteSurvey= >/dev/null 2>&1');
	system('sleep 5');
	return parse_survey(run('timeout 15 iwpriv ' + dev + ' get_site_survey'), band);
}

export function scan_all() {
	let r = scan_band('apclix0', '5g');
	for (let e in scan_band('apcli0', '2g'))
		push(r, e);
	return r;
}

export function load_creds() {
	let c = cursor();
	let arr = [];
	if (!c.load('wifinic'))
		return arr;
	c.foreach('wifinic', 'network', (s) => {
		if (s.ssid)
			push(arr, {
				name: s['.name'], ssid: s.ssid,
				key: s.key ? s.key : '',
				encryption: s.encryption ? s.encryption : '',
				last_ok: s.last_ok ? int(s.last_ok) : 0,
				seq: s.seq ? int(s.seq) : 0,
				auto: (s.auto == '0') ? 0 : 1,
				bssid: s.bssid ? s.bssid : ''
			});
	});
	sort(arr, (x, y) => {
		if (x.seq != y.seq)
			return x.seq > y.seq ? -1 : 1;
		return x.last_ok > y.last_ok ? -1 : (x.last_ok < y.last_ok ? 1 : 0);
	});
	return arr;
}

export function save_cred(ssid, key, enc) {
	let c = cursor();
	if (!c.load('wifinic'))
		return false;
	let name = null;
	c.foreach('wifinic', 'network', (s) => { if (s.ssid == ssid) name = s['.name']; });
	if (!name)
		name = c.add('wifinic', 'network');
	c.set('wifinic', name, 'ssid', ssid);
	c.set('wifinic', name, 'key', key ? key : '');
	c.set('wifinic', name, 'encryption', enc);
	if (!c.get('wifinic', name, 'last_ok'))
		c.set('wifinic', name, 'last_ok', '0');
	let av = c.get('wifinic', name, 'auto');
	if (av == null || av == '')
		c.set('wifinic', name, 'auto', '1');
	c.commit('wifinic');
	return true;
}

export function add_cred(ssid, key, enc, bssid) {
	let c = cursor();
	if (!c.load('wifinic'))
		return false;
	let name = null;
	c.foreach('wifinic', 'network', (s) => { if (s.ssid == ssid) name = s['.name']; });
	if (!name)
		name = c.add('wifinic', 'network');
	c.set('wifinic', name, 'ssid', ssid);
	c.set('wifinic', name, 'key', key ? key : '');
	c.set('wifinic', name, 'encryption', enc ? enc : (key ? 'psk2' : 'none'));
	if (bssid)
		c.set('wifinic', name, 'bssid', bssid);
	else
		c.delete('wifinic', name, 'bssid');
	if (!c.get('wifinic', name, 'last_ok'))
		c.set('wifinic', name, 'last_ok', '0');
	let av = c.get('wifinic', name, 'auto');
	if (av == null || av == '')
		c.set('wifinic', name, 'auto', '1');
	c.commit('wifinic');
	return true;
}

export function touch_cred(ssid) {
	let c = cursor();
	if (!c.load('wifinic'))
		return;
	let name = null;
	let maxseq = 0;
	c.foreach('wifinic', 'network', (s) => {
		if (s.ssid == ssid)
			name = s['.name'];
		let q = s.seq ? int(s.seq) : 0;
		if (q > maxseq)
			maxseq = q;
	});
	if (name) {
		c.set('wifinic', name, 'last_ok', sprintf('%d', time()));
		c.set('wifinic', name, 'seq', sprintf('%d', maxseq + 1));
		c.commit('wifinic');
	}
}

export function delete_cred(ssid) {
	let c = cursor();
	if (!c.load('wifinic'))
		return false;
	let name = null;
	c.foreach('wifinic', 'network', (s) => { if (s.ssid == ssid) name = s['.name']; });
	if (!name)
		return false;
	c.delete('wifinic', name);
	c.commit('wifinic');
	return true;
}

export function set_cred_auto(ssid, on) {
	let c = cursor();
	if (!c.load('wifinic'))
		return false;
	let name = null;
	c.foreach('wifinic', 'network', (s) => { if (s.ssid == ssid) name = s['.name']; });
	if (!name)
		return false;
	c.set('wifinic', name, 'auto', on ? '1' : '0');
	c.commit('wifinic');
	return true;
}

export function radio_override(dev, opt) {
	let c = cursor();
	if (!c.load('wifinic'))
		return null;
	let v = c.get('wifinic', dev, opt);
	return v ? v : null;
}

export function find_sta() {
	let c = cursor();
	if (!c.load('wireless'))
		return null;
	let sta = null;
	c.foreach('wireless', 'wifi-iface', (s) => {
		if (!sta && s.mode == 'sta')
			sta = { name: s['.name'], device: s.device, ssid: s.ssid, encryption: s.encryption ? s.encryption : '' };
	});
	return sta;
}

export function apply_sta(dev, band, ssid, enc, key, ch) {
	let c = cursor();
	if (!c.load('wireless'))
		return false;
	let ovc = radio_override(dev, 'country');
	let ovt = radio_override(dev, 'txpower');
	let ovh = radio_override(dev, 'htmode');
	c.set('wireless', dev, 'country', ovc ? ovc : ((band == '5g') ? 'US' : 'CN'));
	c.set('wireless', dev, 'channel', sprintf('%d', ch));
	c.set('wireless', dev, 'htmode', ovh ? ovh : ((band == '5g') ? 'VHT80' : 'HT40'));
	c.set('wireless', dev, 'txpower', ovt ? ovt : '100');
	c.set('wireless', dev, 'txburst', '1');
	c.set('wireless', dev, 'wmm', '1');
	let name = null;
	c.foreach('wireless', 'wifi-iface', (s) => { if (s.mode == 'sta') name = s['.name']; });
	if (!name)
		name = c.add('wireless', 'wifi-iface');
	c.set('wireless', name, 'device', dev);
	c.set('wireless', name, 'network', 'lan');
	c.set('wireless', name, 'mode', 'sta');
	c.set('wireless', name, 'ssid', ssid);
	c.set('wireless', name, 'encryption', enc);
	if (enc != 'none')
		c.set('wireless', name, 'key', key ? key : '');
	else
		c.delete('wireless', name, 'key');
	c.delete('wireless', name, 'disabled');
	c.commit('wireless');
	return true;
}

function uptime_s() {
	let t = trim(run('cat /proc/uptime'));
	if (!t)
		return 0;
	let p = split(t, ' ');
	if (length(p) < 1)
		return 0;
	return +p[0];
}

function dmesg_ts(line) {
	let i = index(line, ']');
	if (i < 2)
		return -1;
	return +trim(substr(line, 1, i - 1));
}

export function fourway_since(t0) {
	let o = run('dmesg | grep PeerPairMsg3Action | tail -1');
	if (length(trim(o)) == 0)
		return false;
	return dmesg_ts(o) >= t0;
}

export function is_healthy_link() {
	let o = run('dmesg | grep -E "PeerPairMsg3Action|APCLI LINK DOWN" | tail -1');
	if (length(trim(o)) == 0)
		return true;
	return index(o, 'PeerPairMsg3Action') >= 0;
}

function linkup_since(t0) {
	let o = run('dmesg | grep ApCliLinkUp | tail -1');
	if (length(trim(o)) == 0)
		return false;
	return dmesg_ts(o) >= t0;
}

function link_deauths_since(t0) {
	let o = run('dmesg | grep -E "APCLI LINK DOWN.*(Reason code=|connect too long)"');
	let n = 0;
	let lu = linkup_since(t0);
	for (let line in split(o, '\n')) {
		if (length(trim(line)) == 0)
			continue;
		if (dmesg_ts(line) < t0)
			continue;
		if (index(line, 'Reason code=') >= 0)
			n = n + 1;
		else if (lu && index(line, 'connect too long') >= 0)
			n = n + 1;
	}
	return n;
}

function poll_assoc(apcli, secs, t0, need4way) {
	let deadline = time() + secs;
	let hard = deadline + 20;
	let up_since = 0;
	let was_up = false;
	let short_drops = 0;
	while ((time() < deadline || was_up) && time() < hard) {
		let up = is_associated(apcli);
		let now = time();
		let fw = need4way ? fourway_since(t0) : true;
		if (up) {
			if (!was_up) {
				up_since = now;
				was_up = true;
			}
			if (now - up_since >= 8 && fw)
				return 0;
		} else if (was_up) {
			if (need4way && now - up_since < 8) {
				short_drops = short_drops + 1;
				if (short_drops >= 2)
					return 5;
			}
			was_up = false;
		}
		if (need4way && !fw && link_deauths_since(t0) >= 1)
			return 5;
		system('sleep 1');
	}
	return 2;
}

export function bringup_and_wait(dev, need4way) {
	let apcli = apcli_for(dev);
	let t0 = uptime_s();
	system('wifi reload >/dev/null 2>&1');
	system('sleep 6');
	apply_rps();
	system('ifconfig ' + dev + ' down >/dev/null 2>&1');
	system('ifconfig ' + apcli + ' up >/dev/null 2>&1');
	system('sleep 1');
	system('iwpriv ' + apcli + ' set ApCliAutoConnect=3 >/dev/null 2>&1');
	let r = poll_assoc(apcli, 30, t0, need4way);
	if (r == 2) {
		system('iwpriv ' + apcli + ' set ApCliAutoConnect=3 >/dev/null 2>&1');
		r = poll_assoc(apcli, 10, t0, need4way);
	}
	if (r == 2) {
		system('iwpriv ' + apcli + ' set SiteSurvey= >/dev/null 2>&1');
		r = poll_assoc(apcli, 15, t0, need4way);
	}
	if (r != 0)
		system('iwpriv ' + apcli + ' set ApCliEnable=0 >/dev/null 2>&1');
	system('ifconfig ' + dev + ' down >/dev/null 2>&1');
	if (r == 0)
		return 0;
	if (r == 5)
		return 5;
	return 2;
}

function load_authfail() {
	let f = STATE_DIR + '/authfail.json';
	if (!fs.access(f))
		return {};
	return safe_json(fs.readfile(f));
}

export function authfail_recent(ssid) {
	let o = load_authfail();
	let ts = o[ssid];
	if (!ts)
		return false;
	return (time() - int(ts)) < AUTHFAIL_COOLDOWN;
}

export function select_candidates(results, creds) {
	let out = [];
	for (let cred in creds) {
		if (cred.auto == 0 || authfail_recent(cred.ssid))
			continue;
		let best = null;
		let enc = null;
		for (let e in results) {
			let hit = (e.ssid != '' && e.ssid == cred.ssid) || (e.ssid == '' && cred.bssid && e.bssid == cred.bssid);
			if (!hit)
				continue;
			let x = enc_from_security(e.sec);
			if (x == null)
				continue;
			if (best == null || e.sig > best.sig) {
				best = e;
				enc = x;
			}
		}
		if (best != null)
			push(out, { cred: cred, entry: best, encryption: enc });
	}
	return out;
}

export function write_status(o) {
	ensure_state_dir();
	write_atomic(STATE_DIR + '/status.json', sprintf('%J', o) + '\n');
}

export function read_status() {
	let f = STATE_DIR + '/status.json';
	if (!fs.access(f))
		return {};
	return safe_json(fs.readfile(f));
}

export function touch_user_ts() {
	ensure_state_dir();
	fs.writefile(STATE_DIR + '/user_ts', sprintf('%d', time()));
}

export function user_busy() {
	let f = STATE_DIR + '/user_ts';
	if (!fs.access(f))
		return false;
	let t = trim(fs.readfile(f));
	if (!t)
		return false;
	return (time() - int(t)) < USER_SUPPRESS;
}

export function mark_authfail(ssid) {
	ensure_state_dir();
	let o = load_authfail();
	o[ssid] = time();
	write_atomic(STATE_DIR + '/authfail.json', sprintf('%J', o) + '\n');
}

export function clear_authfail(ssid) {
	let o = load_authfail();
	if (!o[ssid])
		return;
	delete o[ssid];
	write_atomic(STATE_DIR + '/authfail.json', sprintf('%J', o) + '\n');
}

export function lock() {
	ensure_state_dir();
	let lf = STATE_DIR + '/lock';
	for (let i = 0; i < 6; i++) {
		if (system('mkdir ' + lf + ' 2>/dev/null') == 0) {
			fs.writefile(lf + '/ts', sprintf('%d', time()));
			return true;
		}
		let ts = 0;
		if (fs.access(lf + '/ts')) {
			let t = trim(fs.readfile(lf + '/ts'));
			if (t)
				ts = int(t);
		}
		if (ts > 0 && time() - ts > 300) {
			system('rm -rf ' + lf);
			continue;
		}
		system('sleep 2');
	}
	return false;
}

export function unlock() {
	system('rm -rf ' + STATE_DIR + '/lock');
}

export function apply_leds(state, err) {
	let cfg = { blue: 'status', yellow: 'status', red: 'status' };
	let c = cursor();
	if (c.load('wifinic')) {
		c.foreach('wifinic', 'led', (s) => {
			if (s.blue)
				cfg.blue = s.blue;
			if (s.yellow)
				cfg.yellow = s.yellow;
			if (s.red)
				cfg.red = s.red;
		});
	}
	let lit = { blue: 0, yellow: 0, red: 0 };
	let blink = false;
	if (state == 'CONNECTED')
		lit.blue = 1;
	else if (state == 'STARTING' || state == 'SCANNING' || state == 'CONNECTING') {
		lit.blue = 1;
		blink = true;
	} else if (state == 'FAILED' && err == 'auth_failed')
		lit.red = 1;
	else
		lit.yellow = 1;
	for (let k, v in lit) {
		let p = '/sys/class/leds/' + k + ':status';
		let m = cfg[k] ? cfg[k] : 'status';
		let on = (m == 'on') || (m == 'status' && v);
		let bl = (m == 'status' && v && blink);
		system('echo none > ' + p + '/trigger 2>/dev/null');
		if (bl)
			system('echo timer > ' + p + '/trigger 2>/dev/null; echo 1000 > ' + p + '/delay_on 2>/dev/null; echo 1000 > ' + p + '/delay_off 2>/dev/null');
		else if (on)
			system('echo 1 > ' + p + '/brightness 2>/dev/null');
		else
			system('echo 0 > ' + p + '/brightness 2>/dev/null');
	}
}
