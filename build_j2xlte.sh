#!/usr/bin/env bash
set -euo pipefail

AUTHOR="${AUTHOR:-anemia004}"
BASE_ZIP="/tmp/j2build/input/lineage-16.0-20261221-UNOFFICIAL-j3xlte.zip"
BOOT_IMG="/tmp/j2build/input/boot_j2dt.img"
OUT_ZIP="/tmp/j2build/lineage-16.0-20261221-UNOFFICIAL-j2xlte-by-${AUTHOR}.zip"

for req in "$BASE_ZIP" "$BOOT_IMG" "$HOME/j2keys/releasekey.x509.pem" "$HOME/j2keys/releasekey.pk8"; do
  if [ ! -f "$req" ]; then
    echo "ERROR: Missing required file: $req"
    exit 1
  fi
done

WORK="/tmp/j2build/work"
rm -rf "$WORK"
mkdir -p "$WORK"/{rom,patch,out_dat}

echo "[1/6] Unpacking untouched OG j3xlte base ROM..."
unzip -q "$BASE_ZIP" -d "$WORK/rom"
brotli -d "$WORK/rom/system.new.dat.br" -o "$WORK/system.new.dat"
rm -f "$WORK/rom/system.new.dat.br"

python3 /tmp/j2build/tools/sdat2img/sdat2img.py \
  "$WORK/rom/system.transfer.list" \
  "$WORK/system.new.dat" \
  "$WORK/system.img"
rm -f "$WORK/system.new.dat"

IMG="$WORK/system.img"

ext4_exists() {
  debugfs -R "stat $1" "$IMG" 2>/dev/null | grep -q "Inode:"
}

get_xattr() {
  local target="$1" out="$2" fallback="$3"
  rm -f "$out"
  debugfs -R "ea_get -f $out $target security.selinux" "$IMG" >/dev/null 2>&1 || true
  if [ ! -s "$out" ]; then
    printf '%s\0' "$fallback" > "$out"
  fi
}

P=""
if ! ext4_exists "/build.prop"; then
  if ext4_exists "/system/build.prop"; then
    P="/system"
  else
    echo "ERROR: build.prop not found in system.img"
    exit 1
  fi
fi
echo "Detected system prefix: '${P:-/}'"

echo "[2/6] Baking j2xlte identity, RAM tuning, vendor fingerprint sync, RIL/Wi-Fi init, clean APN, pmf=0, and netd hotspot fix..."

# A. Patch build.prop (SM-J210F / j2xlte + Author + safe 2 GB RAM tuning)
debugfs -R "dump $P/build.prop $WORK/patch/build.prop" "$IMG"
get_xattr "$P/build.prop" "$WORK/patch/build.xattr" "u:object_r:system_file:s0"

AUTHOR="$AUTHOR" python3 - "$WORK/patch/build.prop" "$WORK/patch/build.new.prop" <<'PY'
import os, re, sys
author = os.environ["AUTHOR"]
lines = open(sys.argv[1], encoding="utf-8", errors="ignore").read().splitlines()
repl = {
    "ro.product.model": "SM-J210F",
    "ro.product.device": "j2xlte",
    "ro.product.name": "lineage_j2xlte",
    "ro.build.product": "j2xlte",
    "ro.lineage.device": "j2xlte",
    "ro.build.user": author,
    "ro.build.host": f"{author}-j2xlte",
    "dalvik.vm.heapmaxfree": "4m",
    "ro.sys.fw.bg_apps_limit": "16",
    "ro.hwui.texture_cache_size": "36",
    "ro.hwui.layer_cache_size": "24",
    "ro.hwui.path_cache_size": "12",
    "ro.hwui.drop_shadow_cache_size": "4",
}
out, seen = [], set()
for line in lines:
    if "=" in line and not line.lstrip().startswith("#"):
        k, v = line.split("=", 1)
        if k in repl:
            out.append(f"{k}={repl[k]}")
            seen.add(k)
            continue
        if k in ("ro.lineage.display.version", "ro.lineage.version", "ro.modversion"):
            new_v = re.sub(r'j3xlte\w*', f'j2xlte-by-{author}', v)
            out.append(f"{k}={new_v}")
            seen.add(k)
            continue
    out.append(line)
for k, v in repl.items():
    if k not in seen:
        out.append(f"{k}={v}")
open(sys.argv[2], "w", encoding="utf-8", newline="\n").write("\n".join(out) + "\n")
PY

debugfs -w "$IMG" <<EOF
rm $P/build.prop
write $WORK/patch/build.new.prop $P/build.prop
sif $P/build.prop mode 0100644
sif $P/build.prop uid 0
sif $P/build.prop gid 0
ea_set -f $WORK/patch/build.xattr $P/build.prop security.selinux
EOF

# A2. Fix post-boot "Internal problem with your device" warning (sync vendor fingerprint)
VP=""
for cand in "$P/vendor/build.prop" "/vendor/build.prop"; do
  if ext4_exists "$cand"; then
    VP="$cand"
    break
  fi
done
if [ -n "$VP" ]; then
  debugfs -R "dump $VP $WORK/patch/vendor.build.prop" "$IMG"
  get_xattr "$VP" "$WORK/patch/vendor.build.xattr" "u:object_r:vendor_file:s0"
  python3 - "$WORK/patch/build.new.prop" "$WORK/patch/vendor.build.prop" "$WORK/patch/vendor.build.new.prop" <<'PYFP'
import sys
sys_fp = ""
for line in open(sys.argv[1], encoding="utf-8", errors="ignore").read().splitlines():
    if line.startswith("ro.build.fingerprint="):
        sys_fp = line.split("=", 1)[1].strip()
        break
assert sys_fp, "ro.build.fingerprint not found in system build.prop"

lines = open(sys.argv[2], encoding="utf-8", errors="ignore").read().splitlines()
out, replaced = [], False
for line in lines:
    if line.startswith("ro.vendor.build.fingerprint="):
        out.append(f"ro.vendor.build.fingerprint={sys_fp}")
        replaced = True
    else:
        out.append(line)
if not replaced:
    out.append(f"ro.vendor.build.fingerprint={sys_fp}")

open(sys.argv[3], "w", encoding="utf-8", newline="\n").write("\n".join(out) + "\n")
print(f"Synced ro.vendor.build.fingerprint -> {sys_fp}")
PYFP
  debugfs -w "$IMG" <<EOF
rm $VP
write $WORK/patch/vendor.build.new.prop $VP
sif $VP mode 0100644
sif $VP uid 0
sif $VP gid 0
ea_set -f $WORK/patch/vendor.build.xattr $VP security.selinux
EOF
else
  echo "WARNING: vendor/build.prop not found in system.img; skipping fingerprint sync"
fi

# B. Inject native RIL telephony.db symlink + prox_cal & SC2331 Wi-Fi neigh init script
# Patch libsec-ril*.so to read /vendor/telephony.db -> /data/user_de/0/.../telephony.db
for lib in libsec-ril.so libsec-ril-dsds.so; do
    debugfs -R "dump $P/vendor/lib/$lib $WORK/patch/$lib" "$IMG"
    python3 - "$WORK/patch/$lib" <<'PYRIL'
import sys
p = sys.argv[1]
old = b"/data/data/com.android.providers.telephony/databases/telephony.db\x00"
new = b"/vendor/telephony.db\x00".ljust(len(old), b"\x00")
data = open(p, "rb").read()
cnt = data.count(old)
assert cnt == 1, f"{p}: expected 1 telephony.db string, found {cnt}"
patched = data.replace(old, new, 1)
assert len(patched) == len(data), f"{p}: size mismatch"
open(p, "wb").write(patched)
print(f"Patched {p} -> /vendor/telephony.db")
PYRIL
done

cat <<'RC' > "$WORK/patch/init.j2xlte_portfix.rc"
# Native SM-J210F (j2xlte) fixes for LineageOS 16.0
on boot
    # Prevent SC2331 CMD_IP_REACHABILITY_LOST (NUD_FAILED) drops on IPv4 & IPv6
    write /proc/sys/net/ipv4/neigh/default/ucast_solicit 10
    write /proc/sys/net/ipv4/neigh/default/mcast_solicit 10
    write /proc/sys/net/ipv4/neigh/default/retrans_time_ms 2000
    write /proc/sys/net/ipv4/neigh/default/base_reachable_time_ms 60000
    write /proc/sys/net/ipv6/neigh/default/ucast_solicit 10
    write /proc/sys/net/ipv6/neigh/default/mcast_solicit 10
    write /proc/sys/net/ipv6/neigh/default/retrans_time_ms 2000
    write /proc/sys/net/ipv6/neigh/default/base_reachable_time_ms 60000

on property:sys.boot_completed=1
    chmod 0644 /efs/FactoryApp/prox_cal
    write /proc/sys/net/ipv4/neigh/wlan0/ucast_solicit 10
    write /proc/sys/net/ipv4/neigh/wlan0/mcast_solicit 10
    write /proc/sys/net/ipv4/neigh/wlan0/retrans_time_ms 2000
    write /proc/sys/net/ipv4/neigh/wlan0/base_reachable_time_ms 60000
    write /proc/sys/net/ipv6/neigh/wlan0/ucast_solicit 10
    write /proc/sys/net/ipv6/neigh/wlan0/mcast_solicit 10
    write /proc/sys/net/ipv6/neigh/wlan0/retrans_time_ms 2000
    write /proc/sys/net/ipv6/neigh/wlan0/base_reachable_time_ms 60000
RC
printf 'u:object_r:system_file:s0\0' > "$WORK/patch/sysfile.xattr"
printf 'u:object_r:vendor_file:s0\0' > "$WORK/patch/vendorfile.xattr"

debugfs -w "$IMG" <<EOF
rm $P/vendor/lib/libsec-ril.so
write $WORK/patch/libsec-ril.so $P/vendor/lib/libsec-ril.so
sif $P/vendor/lib/libsec-ril.so mode 0100644
sif $P/vendor/lib/libsec-ril.so uid 0
sif $P/vendor/lib/libsec-ril.so gid 0
ea_set -f $WORK/patch/vendorfile.xattr $P/vendor/lib/libsec-ril.so security.selinux
rm $P/vendor/lib/libsec-ril-dsds.so
write $WORK/patch/libsec-ril-dsds.so $P/vendor/lib/libsec-ril-dsds.so
sif $P/vendor/lib/libsec-ril-dsds.so mode 0100644
sif $P/vendor/lib/libsec-ril-dsds.so uid 0
sif $P/vendor/lib/libsec-ril-dsds.so gid 0
ea_set -f $WORK/patch/vendorfile.xattr $P/vendor/lib/libsec-ril-dsds.so security.selinux
rm $P/vendor/telephony.db
symlink $P/vendor/telephony.db /data/user_de/0/com.android.providers.telephony/databases/telephony.db
sif $P/vendor/telephony.db uid 0
sif $P/vendor/telephony.db gid 0
ea_set -f $WORK/patch/vendorfile.xattr $P/vendor/telephony.db security.selinux
rm $P/etc/init/init.j2xlte_portfix.rc
write $WORK/patch/init.j2xlte_portfix.rc $P/etc/init/init.j2xlte_portfix.rc
sif $P/etc/init/init.j2xlte_portfix.rc mode 0100644
sif $P/etc/init/init.j2xlte_portfix.rc uid 0
sif $P/etc/init/init.j2xlte_portfix.rc gid 0
ea_set -f $WORK/patch/sysfile.xattr $P/etc/init/init.j2xlte_portfix.rc security.selinux
EOF

# Verify symlink target and SELinux label inside system.img
LNK_TGT=$(debugfs -R "cat $P/vendor/telephony.db" "$IMG" 2>/dev/null)
[ "$LNK_TGT" = "/data/user_de/0/com.android.providers.telephony/databases/telephony.db" ] || { echo "ERROR: bad symlink target: $LNK_TGT"; exit 1; }
debugfs -R "ea_get $P/vendor/telephony.db security.selinux" "$IMG" | grep -q "u:object_r:vendor_file:s0" || { echo "ERROR: missing vendor_file xattr"; exit 1; }

# C. Strip broken MSISDN credentials from apns-conf.xml
for APN in "$P/etc/apns-conf.xml" "$P/product/etc/apns-conf.xml"; do
  if ext4_exists "$APN"; then
    debugfs -R "dump $APN $WORK/patch/apns.xml" "$IMG"
    get_xattr "$APN" "$WORK/patch/apns.xattr" "u:object_r:system_file:s0"
    sed 's/user="MSISDN"/user=""/g; s/password="MSISDN"/password=""/g' "$WORK/patch/apns.xml" > "$WORK/patch/apns.clean.xml"
    debugfs -w "$IMG" <<EOF
rm $APN
write $WORK/patch/apns.clean.xml $APN
sif $APN mode 0100644
sif $APN uid 0
sif $APN gid 0
ea_set -f $WORK/patch/apns.xattr $APN security.selinux
EOF
  fi
done

# D. SC2331 Wi-Fi fix: set pmf=0 in wpa_supplicant_overlay.conf
WF=""
for cand in "$P/vendor/etc/wifi/wpa_supplicant_overlay.conf" "/vendor/etc/wifi/wpa_supplicant_overlay.conf"; do
  if ext4_exists "$cand"; then
    WF="$cand"
    break
  fi
done
if [ -z "$WF" ]; then
  echo "ERROR: wpa_supplicant_overlay.conf not found in system.img"
  exit 1
fi

debugfs -R "dump $WF $WORK/patch/wpa_overlay.conf" "$IMG"
get_xattr "$WF" "$WORK/patch/wpa_overlay.xattr" "u:object_r:vendor_configs_file:s0"
tr -d '\r' < "$WORK/patch/wpa_overlay.conf" | sed 's/^pmf=.*/pmf=0/' > "$WORK/patch/wpa_overlay.new.conf"
grep -q '^pmf=0$' "$WORK/patch/wpa_overlay.new.conf" || printf '\npmf=0\n' >> "$WORK/patch/wpa_overlay.new.conf"

debugfs -w "$IMG" <<EOF
rm $WF
write $WORK/patch/wpa_overlay.new.conf $WF
sif $WF mode 0100644
sif $WF uid 0
sif $WF gid 0
ea_set -f $WORK/patch/wpa_overlay.xattr $WF security.selinux
EOF

# E. Hotspot / tethering fix: replace unsupported "-j CT --helper ftp" in netd
if ext4_exists "$P/bin/netd"; then
  debugfs -R "dump $P/bin/netd $WORK/patch/netd" "$IMG"
  get_xattr "$P/bin/netd" "$WORK/patch/netd.xattr" "u:object_r:netd_exec:s0"
  python3 - "$WORK/patch/netd" <<'PYNETD'
import sys
p = sys.argv[1]
data = open(p, "rb").read()
old = b"-j CT --helper ftp\x00"
new = b"-j RETURN" + b"\x00" * (len(old) - 9)
cnt = data.count(old)
assert cnt == 1, f"{p}: expected 1 match for {old!r}, found {cnt}"
patched = data.replace(old, new, 1)
assert len(patched) == len(data), f"{p}: size mismatch after patch"
open(p, "wb").write(patched)
print(f"Patched {p}: replaced {old!r} -> {new!r} (1x)")
PYNETD
  debugfs -w "$IMG" <<EOF
rm $P/bin/netd
write $WORK/patch/netd $P/bin/netd
sif $P/bin/netd mode 0100755
sif $P/bin/netd uid 0
sif $P/bin/netd gid 2000
ea_set -f $WORK/patch/netd.xattr $P/bin/netd security.selinux
EOF
else
  echo "ERROR: $P/bin/netd not found in system.img"
  exit 1
fi

# Verify patched Wi-Fi overlay & ext4 filesystem integrity
echo "--- Patched $WF ---"
debugfs -R "cat $WF" "$IMG"
echo ""
e2fsck -n -f "$IMG"

echo "[3/6] Moving raw system.new.dat (fast-flash)..."
img2simg "$IMG" "$WORK/system.sparse.img"
rm -f "$IMG"

python3 /tmp/j2build/tools/img2sdat/img2sdat.py "$WORK/system.sparse.img" -o "$WORK/out_dat" -v 4 -p system
rm -f "$WORK/system.sparse.img"

mv -f "$WORK/out_dat/system.new.dat" "$WORK/rom/system.new.dat"
mv -f "$WORK/out_dat/system.transfer.list" "$WORK/rom/system.transfer.list"
mv -f "$WORK/out_dat/system.patch.dat" "$WORK/rom/system.patch.dat"
rm -rf "$WORK/out_dat" "$WORK/patch"

echo "[4/6] Swapping boot_j2dt.img and patching updater-script..."
rm -f "$WORK/rom/META-INF/MANIFEST.MF" "$WORK/rom/META-INF/CERT.SF" "$WORK/rom/META-INF/CERT.RSA"
cp -f "$BOOT_IMG" "$WORK/rom/boot.img"

AUTHOR="$AUTHOR" python3 - "$WORK/rom/META-INF/com/google/android/updater-script" <<'PY'
import os, pathlib, sys
author = os.environ["AUTHOR"]
p = pathlib.Path(sys.argv[1])
txt = p.read_text(encoding="utf-8", errors="ignore").replace("\r\n", "\n")

idx = txt.find("assert(")
if idx != -1:
    depth, in_str, esc, end = 0, False, False, -1
    for i in range(idx + 6, len(txt)):
        ch = txt[i]
        if in_str:
            if esc: esc = False
            elif ch == "\\": esc = True
            elif ch == '"': in_str = False
            continue
        if ch == '"': in_str = True
        elif ch == "(": depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                end = i + 1
                while end < len(txt) and txt[end] in " \t": end += 1
                if end < len(txt) and txt[end] == ";": end += 1
                break
    if end != -1:
        new_assert = (
            'assert(getprop("ro.product.device") == "j2xlte" || '
            'getprop("ro.build.product") == "j2xlte" || '
            'getprop("ro.product.device") == "j2xltedd" || '
            'getprop("ro.build.product") == "j2xltedd" || '
            'abort("E3004: This package is for Samsung Galaxy J2 2016 (j2xlte); this device is " + getprop("ro.product.device") + "."););\n'
            'ui_print("========================================");\n'
            'ui_print("  LineageOS 16.0 - Galaxy J2 2016 (SM-J210F)");\n'
            f'ui_print("  Device: j2xlte | Port by {author}");\n'
            'ui_print("========================================");'
        )
        txt = txt[:idx] + new_assert + txt[end:]

efs_hook = (
    '\nui_print("Calibrating CM36672P proximity sensor (0x07d0)...");\n'
    'run_program("/sbin/sh", "-c", "umount /efs 2>/dev/null; mkdir -p /tmp/j2efs && '
    'mount -t ext4 -o rw /dev/block/mmcblk0p17 /tmp/j2efs && mkdir -p /tmp/j2efs/FactoryApp && '
    'printf \'\\\\320\\\\007\' > /tmp/j2efs/FactoryApp/prox_cal && '
    'chown 1000:1000 /tmp/j2efs/FactoryApp/prox_cal && chmod 0644 /tmp/j2efs/FactoryApp/prox_cal && '
    'chcon u:object_r:system_data_file:s0 /tmp/j2efs/FactoryApp/prox_cal 2>/dev/null; '
    'sync; umount /tmp/j2efs 2>/dev/null; true");\n'
)
marker = "set_progress(1.000000);"
txt = txt.replace(marker, efs_hook + marker, 1) if marker in txt else txt + efs_hook
p.write_text(txt, encoding="utf-8")
PY

echo "[5/6] Packing & signing final ROM ZIP..."
(
  cd "$WORK/rom"
  rm -f system.new.dat.br
  [ -f system.new.dat ] || { echo "ERROR: system.new.dat missing"; exit 1; }
  python3 - << 'SG_BANNER_EOF'
import pathlib, re

us = pathlib.Path("META-INF/com/google/android/updater-script")
txt = us.read_text(encoding="utf-8")
txt = txt.replace("system.new.dat.br", "system.new.dat")

banner_lines = [
    r"========================================",
    r"     _   ___  __  __  _    _____   ___  ",
    r"  _ | | |_  ) \ \/ / | |  |_   _| | __| ",
    r" | || |  / /   >  <  | |_   | |   | _|  ",
    r"  \__/  /___| /_/\_\ |___|  |_|   |___| ",
    r"========================================",
    r" ROM     : LineageOS 16.0 (Android 9)   ",
    r" Device  : Galaxy J2 2016 (SM-J210F)    ",
    r" Ported  : anemia004                    ",
    r" Fixed   : anemia004                    ",
    r" Source  : github.com/anemia004         ",
    r"========================================",
]
banner = "".join(
    'ui_print("' + l.replace("\\", "\\\\").replace('"', '\\"') + '");\n'
    for l in banner_lines
)

txt = re.sub(
    r'ui_print\("=+"\);\nui_print\("[^"]*Port by[^"]*"\);\nui_print\("=+"\);\n?',
    "",
    txt,
    count=1,
)
us.write_text(banner + txt, encoding="utf-8")
SG_BANNER_EOF
  zip -qry -1 "$WORK/unsigned.zip" system.new.dat
  zip -qry -u -1 "$WORK/unsigned.zip" . -x system.new.dat
)
rm -rf "$WORK/rom"

SIGNAPK_BIN="$(readlink -f "$(command -v signapk)")"
if [[ "$SIGNAPK_BIN" == *.jar ]]; then
  java -Xmx2048m -Djava.library.path=/usr/lib/x86_64-linux-gnu/jni:/usr/lib/jni \
    -jar "$SIGNAPK_BIN" -w \
    "$HOME/j2keys/releasekey.x509.pem" "$HOME/j2keys/releasekey.pk8" \
    "$WORK/unsigned.zip" "$OUT_ZIP"
else
  signapk -w "$HOME/j2keys/releasekey.x509.pem" "$HOME/j2keys/releasekey.pk8" \
    "$WORK/unsigned.zip" "$OUT_ZIP"
fi
rm -rf "$WORK"

echo "[6/6] Done!"
ls -lh "$OUT_ZIP"
sha256sum "$OUT_ZIP"
