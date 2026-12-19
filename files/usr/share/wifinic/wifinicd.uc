#!/usr/bin/ucode
// /usr/share/wifinic/wifinicd.uc — wifinic connection manager (procd respawn, poll loop; no uloop)
import {
	STATE_DIR, log_msg, ensure_state_dir, run, is_associated, apcli_for,
	scan_all, load_creds, touch_cred, find_sta, apply_sta, bringup_and_wait,
	select_candidates, write_status, user_busy, mark_authfail, lock, unlock,
	is_healthy_link, portal_apply, apply_leds, read_status
} from '/usr/share/wifinic/lib.uc';

const DOWN_GRACE = 12;

ensure_state_dir();
let last_down = 0;
let state = 'STARTING';

function set_state(st, extra) {
	state = st;
	let err = (extra && extra.error) ? extra.error : '';
	let o = { state: st, ts: time() };
	if (extra)
		for (let k, v in extra)
			o[k] = v;
	write_status(o);
	apply_leds(st, err);
	let mode = 'transition';
	if (st == 'CONNECTED')
		mode = 'bridge';
	else if (st == 'IDLE' || st == 'NO_NETWORK' || st == 'FAILED')
		mode = 'config';
	portal_apply(mode);
}

set_state('STARTING');
system('sleep 5');

while (true) {
	if (user_busy()) {
		system('sleep 3');
		continue;
	}
	let sta = find_sta();
	let connected = false;
	if (sta && sta.ssid)
		connected = is_associated(apcli_for(sta.device)) && (sta.encryption == 'none' || is_healthy_link());
	if (connected) {
		last_down = 0;
		if (state != 'CONNECTED') {
			let old = read_status();
			let extra = { ssid: sta.ssid, device: sta.device,
				band: (sta.device == 'rax0') ? '5g' : '2g' };
			let lch = old.channel ? old.channel : 0;
			let lsig = old.rssi ? old.rssi : 0;
			if (!lch) {
				let iw = run('iwinfo ' + apcli_for(sta.device) + ' info 2>/dev/null');
				let ci = index(iw, 'Channel:');
				if (ci >= 0) {
					let cseg = split(trim(substr(iw, ci + 8)), ' ');
					if (length(cseg) > 0)
						lch = int(cseg[0]);
				}
			}
			if (!lsig) {
				let stt = run('iwpriv ' + apcli_for(sta.device) + ' stat 2>/dev/null');
				for (let ln in split(stt, '\n')) {
					if (index(ln, 'RSSI') < 0)
						continue;
					let eq = index(ln, '=');
					if (eq < 0)
						continue;
					let rseg = split(trim(substr(ln, eq + 1)), ' ');
					if (length(rseg) > 0) {
						lsig = int(rseg[0]);
						if (lsig)
							break;
					}
				}
			}
			if (lch)
				extra.channel = lch;
			if (lsig)
				extra.rssi = lsig;
			set_state('CONNECTED', extra);
		}
		system('sleep 4');
		continue;
	}
	if (last_down == 0)
		last_down = time();
	if (time() - last_down < DOWN_GRACE) {
		system('sleep 3');
		continue;
	}
	if (!lock()) {
		system('sleep 3');
		continue;
	}
	let creds = load_creds();
	if (length(creds) == 0) {
		set_state('IDLE');
		unlock();
		last_down = 0;
		system('sleep 10');
		continue;
	}
	set_state('SCANNING');
	let res = scan_all();
	let cands = select_candidates(res, creds);
	if (length(cands) == 0) {
		set_state('NO_NETWORK');
		unlock();
		last_down = 0;
		system('sleep 15');
		continue;
	}
	let ok = false;
	let err = '';
	let ok_ssid = '';
	let ok_band = ''; let ok_ch = 0; let ok_sig = 0;
	for (let cand in cands) {
		let dev = (cand.entry.band == '5g') ? 'rax0' : 'ra0';
		set_state('CONNECTING', { ssid: cand.cred.ssid, band: cand.entry.band,
			channel: cand.entry.ch, rssi: cand.entry.sig });
		apply_sta(dev, cand.entry.band, cand.cred.ssid, cand.encryption, cand.cred.key, cand.entry.ch);
		let rc = bringup_and_wait(dev, cand.encryption != 'none');
		if (rc == 0) {
			touch_cred(cand.cred.ssid);
			ok = true;
			ok_ssid = cand.cred.ssid;
			ok_band = cand.entry.band;
			ok_ch = cand.entry.ch;
			ok_sig = cand.entry.sig;
			log_msg(6, 'connected ' + cand.cred.ssid + ' ' + cand.entry.band + ' ch' + cand.entry.ch);
			break;
		}
		err = (rc == 5) ? 'auth_failed' : 'connect_timeout';
		if (rc == 5)
			mark_authfail(cand.cred.ssid);
		log_msg(4, 'connect fail ' + cand.cred.ssid + ' ' + err);
	}
	if (ok) {
		set_state('CONNECTED', { ssid: ok_ssid, band: ok_band, channel: ok_ch, rssi: ok_sig });
	} else {
		set_state('FAILED', { error: err });
	}
	unlock();
	last_down = 0;
	system('sleep 3');
	if (!ok)
		system('sleep 30');
}
