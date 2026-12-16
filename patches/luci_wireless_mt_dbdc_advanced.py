#!/usr/bin/env python3
"""Expose mt_dbdc wireless device options that mt_dbdc.sh really consumes.

Applied by the CI workflow right after `scripts/feeds update -a`, before
`scripts/feeds install -a`, so the patched LuCI source gets built and
minified normally. Idempotent; fails loudly if the upstream anchor changes.
"""
import sys

TWT_ANCHOR = (
    "\t\t\t\t\to = ss.taboption('advanced', form.ListValue, 'twt', _('Target Wake Time'));\n"
    "\t\t\t\t\to.value('', _('Disable'));\n"
    "\t\t\t\t\to.value('1', _('Enable'));\n"
    "\t\t\t\t\to.value('2', _('Force'));\n"
)

EXTRA = """
					/* mt_dbdc (MTK closed driver): options consumed by /lib/netifd/wireless/mt_dbdc.sh */
					o = ss.taboption('advanced', form.Flag, 'txburst', _('TX Burst'));
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'wmm', _('WMM'));
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'ldpc', _('Tx LDPC'), _('Low-Density Parity-Check'));
					o.default = o.enabled;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'tx_stbc', _('TX STBC'));
					o.default = o.enabled;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'greenfield', _('Greenfield'));
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'short_gi_20', _('Short GI (20MHz)'));
					o.default = o.enabled;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'short_gi_40', _('Short GI (40MHz)'));
					o.default = o.enabled;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Value, 'frag', _('Fragmentation Threshold'));
					o.datatype = 'min(256)';
					o.placeholder = 2346;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Value, 'rts', _('RTS/CTS Threshold'));
					o.datatype = 'uinteger';
					o.placeholder = 2347;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Value, 'maxassoc', _('Max STA'));
					o.datatype = 'uinteger';
					o.placeholder = 0;
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'greenap', _('Green AP'));
					o.ucisection = radioNet.getWifiDeviceName();

					o = ss.taboption('advanced', form.Flag, 'smart', _('Smart'));
					o.default = o.enabled;
					o.ucisection = radioNet.getWifiDeviceName();
"""

ZH = [
    ("TX Burst", "TX 突发发送"),
    ("WMM", "WMM"),
    ("TX STBC", "STBC（发送）"),
    ("Greenfield", "Greenfield 前导码"),
    ("Short GI (20MHz)", "短 GI (20MHz)"),
    ("Short GI (40MHz)", "短 GI (40MHz)"),
    ("Max STA", "最大接入客户端数"),
    ("Green AP", "Green AP（绿色节能）"),
    ("Smart", "Smart 模式"),
]


def patch_wireless(path):
    with open(path, encoding="utf-8") as f:
        s = f.read()
    if "'txburst', _('TX Burst')" in s:
        print("luci wireless patch: already applied")
        return
    if s.count(TWT_ANCHOR) != 1:
        raise SystemExit("luci wireless patch: twt anchor not unique (%d)" % s.count(TWT_ANCHOR))
    s = s.replace(TWT_ANCHOR, TWT_ANCHOR + EXTRA, 1)
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(s)
    print("luci wireless patch: applied")


def patch_po(path):
    with open(path, encoding="utf-8") as f:
        s = f.read()
    add = ""
    for msgid, msgstr in ZH:
        if ('msgid "%s"' % msgid) in s:
            continue
        add += '\nmsgid "%s"\nmsgstr "%s"\n' % (msgid, msgstr)
    if not add:
        print("luci zh_Hans po patch: nothing to add")
        return
    if not s.endswith("\n"):
        s += "\n"
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(s + add)
    print("luci zh_Hans po patch: applied")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("usage: %s wireless.js [base.po]" % sys.argv[0])
    patch_wireless(sys.argv[1])
    if len(sys.argv) > 2:
        patch_po(sys.argv[2])
