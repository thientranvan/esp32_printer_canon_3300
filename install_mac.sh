#!/bin/sh
set -eu
export LC_ALL=C
if [ "$(id -u)" -ne 0 ]; then
  echo "Run: sudo sh install_mac.sh" >&2
  exit 1
fi
# One invocation installs the three known stations from any network.
if [ "${1:-}" != --single ] && [ "${1:-}" != --remote ]; then
  failed=0
  while IFS='|' read -r station_ip station_id station_name; do
    /bin/sh "$0" --remote "$station_ip" "$station_id" "$station_name" || failed=1
  done <<'STATIONS'
192.168.1.199|esp32-98c377a136b0|Máy 1
192.168.1.200|esp32-1051db78a8fc|Máy 2
192.168.1.201|esp32-1051db786a34|Máy 3
STATIONS
  exit "$failed"
fi
remote=false
if [ "${1:-}" = --remote ]; then
  [ "$#" -eq 4 ] || exit 1
  remote=true; remote_id=$3; remote_name=$4
  set -- "$2" "$remote_name"
elif [ "${1:-}" = --single ]; then
  shift
fi
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
target_dir=/Library/Printers/ESP32Printer
cache_dir="/Library/Application Support/ESP32Printer"
host=${1:-}
if [ -z "$host" ]; then printf 'ESP IPv4 address: '; IFS= read -r host; fi
/usr/bin/perl -e 'exit !($ARGV[0] =~ /\A(?:[0-9]{1,3}\.){3}[0-9]{1,3}\z/ && !grep { $_ > 255 } split /\./, $ARGV[0])' "$host" || { echo 'Invalid IPv4 address.' >&2; exit 1; }
if [ "$remote" = true ]; then
  id=$remote_id; name=$remote_name
  case "$host|$id" in
    '192.168.1.199|esp32-98c377a136b0'|'192.168.1.200|esp32-1051db78a8fc'|'192.168.1.201|esp32-1051db786a34') ;;
    *) echo 'Unknown remote station.' >&2; exit 1 ;;
  esac
else
profile=$(/usr/bin/mktemp)
trap '/bin/rm -f "$profile"' EXIT
/usr/bin/curl --fail --silent --show-error --noproxy '*' --connect-timeout 10 --max-time 15 "http://$host/setup/profile.json" -o "$profile"
id=$(/usr/bin/plutil -extract id raw -o - "$profile")
name=${2:-$(/usr/bin/plutil -extract name raw -o - "$profile")}
/usr/bin/perl -e 'exit !($ARGV[0] =~ /\Aesp32-[0-9a-f]{12}\z/ && $ARGV[0] ne "esp32-000000000000" && length($ARGV[1]) && length($ARGV[1]) <= 192 && $ARGV[1] !~ /[\x00-\x1f\x7f\\\/";]/)' "$id" "$name" || { echo 'Invalid station ID/name.' >&2; exit 1; }
[ "$(/usr/bin/plutil -extract schema raw -o - "$profile")" = 1 ]
[ "$(/usr/bin/plutil -extract model raw -o - "$profile")" = LBP3300 ]
[ "$(/usr/bin/plutil -extract ip raw -o - "$profile")" = "$host" ]
/bin/rm -f "$profile"
trap - EXIT
fi
queue=ESP32_$(printf '%s' "$id" | /usr/bin/tr -d '-')
cache_dir="$cache_dir/$id"
legacy_cache_dir="/Library/Caches/ESP32Printer/$id"
uri="esp32capt://$host:9100/$id"
printf 'Station: %s / %s / %s\n' "$name" "$id" "$host"
driver_filter=/Library/Printers/Canon/CUPSCAPT2/Bins/capdftopdl
driver_ppd=/Library/Printers/PPDs/Contents/Resources/CNMC2LBP3300AUK.ppd.gz
backend_sha=a7e4a2357d08b30cd38aef5503f78c19f74645b32206d5b930ef5d614b0c4505
backend_url=https://raw.githubusercontent.com/thientranvan/esp32_printer_canon_3300/189add4197b852b7507b648d13acff37244d8b8d/mac_backend.pl
jobs=$(/usr/bin/lpstat -W not-completed -o 2>/dev/null | /usr/bin/grep -E '^(ESP32_esp32|Canon_LBP3300_ESP32)-' || true)
# A stopped queue runs no backend; its held jobs resume through the new backend,
# which waits for or archives an old cloud receipt and never resends it.
active=
for job_queue in $(printf '%s\n' "$jobs" | /usr/bin/sed -n 's/^\([A-Za-z0-9_]*\)-[0-9][0-9]* .*/\1/p' | /usr/bin/sort -u); do
  /usr/bin/lpstat -p "$job_queue" 2>/dev/null | /usr/bin/grep -qw disabled || active=1
done
if [ -n "$active" ] || [ -e "$cache_dir/pending.txt" ] || [ -e "$legacy_cache_dir/pending.txt" ]; then
  echo 'Resolve existing/uncertain print jobs before installing; no jobs were deleted.' >&2
  exit 1
fi
# Persistent state must not live under an OS-purgeable cache directory.
# Preserve legacy identity/receipts; never merge two independently active stores.
if [ ! -d "$cache_dir" ] && [ -d "$legacy_cache_dir" ]; then
  /usr/bin/install -d -m 700 "$(dirname "$cache_dir")"
  migration=$(/usr/bin/mktemp -d "$cache_dir.migrate.XXXXXX")
  if ! /bin/cp -pR "$legacy_cache_dir/." "$migration/"; then
    /bin/rm -rf "$migration"; exit 1
  fi
  /usr/bin/perl -e 'rename($ARGV[0],$ARGV[1]) or die "Cannot publish migrated state\n"' "$migration" "$cache_dir"
fi
current_uri=$(/usr/bin/lpstat -v "$queue" 2>/dev/null || true)
if [ -n "$current_uri" ]; then
  case "$current_uri" in
    *"esp32capt://"*":9100/$id") ;;
    *) echo 'Existing printer name has a different device URI; installation stopped.' >&2; exit 1 ;;
  esac
fi
work=$(/usr/bin/mktemp -d)
mounted=false
cleanup() {
  if [ "$mounted" = true ]; then /usr/bin/hdiutil detach "$work/mount" >/dev/null 2>&1 || true; fi
  /bin/rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ ! -x "$driver_filter" ] || [ ! -f "$driver_ppd" ]; then
  major=$(/usr/bin/sw_vers -productVersion | /usr/bin/cut -d. -f1)
  if [ "$major" -lt 11 ] || [ "$major" -gt 27 ]; then
    echo 'Automatic CAPT installation supports macOS 11.7.11-27 only. Check Canon OS compatibility.' >&2
    exit 1
  fi
  if [ "$major" -eq 11 ] && ! /usr/bin/sw_vers -productVersion | /usr/bin/awk -F. '{exit !(($2 > 7) || ($2 == 7 && $3 >= 11))}'; then
    echo 'Canon requires macOS 11.7.11 or newer.' >&2; exit 1
  fi
  echo 'Downloading official Canon CAPT 10.0.10 (43 MB)...'
  echo 'Canon information/license: https://vn.canon/en/support/0101321320'
  /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 --connect-timeout 15 --max-time 300 \
    https://gdlp01.c-wss.com/gds/3/0100013213/01/mac-capt-v10010-uken.dmg -o "$work/capt.dmg"
  actual=$(/usr/bin/shasum -a 256 "$work/capt.dmg" | /usr/bin/cut -d' ' -f1)
  if [ "$actual" != f116426b93443a420181a15e35e50f3a1cfaa3cb69c1b25ada9a752eb51e2819 ]; then
    echo 'Canon download SHA-256 mismatch. Nothing was installed.' >&2; exit 1
  fi
  /bin/mkdir "$work/mount"
  /usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$work/mount" "$work/capt.dmg" >/dev/null
  mounted=true
  package="$work/mount/MacOSX/Canon_CAPT_Installer.pkg"
  /usr/sbin/pkgutil --check-signature "$package" > "$work/signature.txt"
  if ! /usr/bin/grep -Fq 'Developer ID Installer: Canon Inc. (XE2XNRRXZ5)' "$work/signature.txt"; then
    echo 'Expected Canon installer identity not found. Nothing was installed.' >&2; exit 1
  fi
  /usr/sbin/spctl --assess --type install "$package"
  echo 'Installing signed Canon CAPT package...'
  /usr/sbin/installer -pkg "$package" -target /
else
  echo 'Canon CAPT already installed; no driver download needed.'
fi
test -x "$driver_filter"
test -f "$driver_ppd"
backend="$source_dir/mac_backend.pl"
if [ ! -f "$backend" ]; then
  backend="$work/mac_backend.pl"
  /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 --connect-timeout 15 --max-time 60 \
    "$backend_url" -o "$backend"
fi
actual=$(/usr/bin/shasum -a 256 "$backend" | /usr/bin/cut -d' ' -f1)
if [ "$actual" != "$backend_sha" ]; then
  echo 'Backend SHA-256 mismatch. Download the current installer and matching backend again.' >&2; exit 1
fi
/usr/bin/perl "$backend" --self-test
/usr/bin/gzip -dc "$driver_ppd" > "$work/Canon_ESP32.ppd"
/usr/bin/grep -Fq 'Canon LBP3300' "$work/Canon_ESP32.ppd"
/usr/bin/perl -pi -e 's/^\*DefaultInputSlot:.*$/*DefaultInputSlot: Cas1/; s/^\*DefaultPageSize:.*$/*DefaultPageSize: A4/; s/^\*DefaultPageRegion:.*$/*DefaultPageRegion: A4/; s/^\*DefaultCNDuplex:.*$/*DefaultCNDuplex: False/' "$work/Canon_ESP32.ppd"
/usr/bin/install -d -m 755 "$target_dir"
/usr/bin/install -d -m 700 "$cache_dir"
# Old cloud receipt: ask the server with the credential that uploaded it. Ended
# jobs are archived (never resent); a running one is left to the backend.
unresolved=false
if [ -e "$cache_dir/cloud-job.json" ]; then
  /usr/bin/perl "$backend" --resolve-cloud "$id" 120 || unresolved=true
fi
cloud_config=${3:-$source_dir/$id.cloud.json}
if [ -n "${3:-}" ] && [ ! -f "$cloud_config" ]; then echo "Cloud configuration file not found." >&2; exit 1; fi
if [ -f "$cloud_config" ]; then
  /usr/bin/perl -MJSON::PP -e '
    local $/;open my $f,"<",$ARGV[0] or die "Cannot read cloud config";my $b=<$f>;
    die "Cloud config too large" if length($b)>4096;my $c=decode_json($b);
    die "Invalid cloud config" unless $c->{schema}==1 && $c->{station_id} eq $ARGV[1] && $c->{token}=~/\A[A-Za-z0-9_-]{32,256}\z/;
  ' "$cloud_config" "$id"
  if [ "$unresolved" = true ] && [ -f "$cache_dir/cloud.json" ]; then
    echo 'Previous cloud job still unresolved; kept current cloud credential. Printing resolves it automatically.' >&2
  else
    /usr/bin/install -m 600 "$cloud_config" "$cache_dir/cloud.json"
  fi
fi
/usr/bin/install -m 644 "$backend" "$target_dir/mac_backend.pl"
if [ "$remote" = true ]; then
  /usr/bin/perl "$target_dir/mac_backend.pl" --enroll-cloud "$host" "$id"
else
  /usr/bin/perl "$target_dir/mac_backend.pl" --enroll "$host" "$id" || echo "LAN installed. Cloud enrollment unavailable; rerun installer after station/server update." >&2
fi
/usr/bin/install -m 644 "$work/Canon_ESP32.ppd" "$target_dir/Canon_ESP32.ppd"
printf '#!/bin/sh\nexec /usr/bin/perl %s/mac_backend.pl "$@"\n' "$target_dir" > "$work/esp32capt"
/usr/bin/install -m 700 "$work/esp32capt" /usr/libexec/cups/backend/esp32capt
if [ -z "$current_uri" ]; then
  /usr/sbin/lpadmin -p "$queue" -E \
    -v "$uri" -P "$target_dir/Canon_ESP32.ppd" \
    -D "$name" -L "ESP32 $host" \
    -o printer-is-shared=false -o printer-error-policy=stop-printer
else
  /usr/sbin/lpadmin -p "$queue" -v "$uri" -D "$name"
fi
label=com.esp32printer.status.$id
plist=/Library/LaunchDaemons/$label.plist
cat > "$work/status.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>/usr/bin/perl</string><string>$target_dir/mac_backend.pl</string><string>--monitor</string><string>$host</string><string>$queue</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>10</integer>
<key>StandardErrorPath</key><string>$cache_dir/status-monitor.log</string></dict></plist>
EOF
/usr/bin/plutil -lint "$work/status.plist"
/bin/launchctl bootout "system/$label" 2>/dev/null || true
/usr/bin/install -o root -g wheel -m 644 "$work/status.plist" "$plist"
/bin/launchctl bootstrap system "$plist"
echo "Installed: $name ($host). Select A4, Cassette 1. Duplex: Canon Print Style / Binding Location; layout/orientation: application print dialog."
# Desktop monitor runs as the logged-in user, never as the CUPS/root daemon.
status_script="$source_dir/installers/esp32-printer-status-mac.js"
status_sha=c413f2cbd573c6555ac8b21af5edd6caba444fc3947e451edb284ec06777379f
if [ ! -f "$status_script" ]; then
  status_script="$work/esp32-printer-status-mac.js"
  /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 \
    https://raw.githubusercontent.com/thientranvan/esp32_printer_canon_3300/64bfdda1888fb39416cf72b8959a81fce402d470/installers/esp32-printer-status-mac.js -o "$status_script"
fi
[ "$(/usr/bin/shasum -a 256 "$status_script" | /usr/bin/cut -d' ' -f1)" = "$status_sha" ] || { echo 'Status monitor checksum mismatch.' >&2; exit 1; }
/usr/bin/install -m 644 "$status_script" "$target_dir/status-mac.js"
# A named app bundle gives the Dock its own identity instead of "osascript".
status_app="$target_dir/Status-$id.app"
# Applets do not forward executable argv to the JavaScript run handler.
/usr/bin/osascript -l JavaScript - "$status_script" "$work/status-app.js" "$host" "$queue" "$name" <<'JXA'
ObjC.import('Foundation');
function run(args) {
 var source=ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError($(args[0]),$.NSUTF8StringEncoding,null));
 if(!source||source.indexOf('function run(argv) {')<0)throw Error('Invalid status source');
 source=source.replace('function run(argv) {','function startStatus(argv) {')+'\nfunction run() {return startStatus('+JSON.stringify(args.slice(2))+');}\n';
 if(!$(source).writeToFileAtomicallyEncodingError($(args[1]),true,$.NSUTF8StringEncoding,null))throw Error('Cannot write configured status app');
}
JXA
/usr/bin/osacompile -s -l JavaScript -o "$status_app" "$work/status-app.js"
/usr/bin/plutil -replace OSAAppletStayOpen -bool true "$status_app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleName -string "$name — Trạm in ESP32" "$status_app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleDisplayName -string "$name — Trạm in ESP32" "$status_app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "com.esp32printer.status.$id" "$status_app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$status_app"
window_label=com.esp32printer.window.$id
window_plist=/Library/LaunchAgents/$window_label.plist
name_xml=$(printf '%s' "$name" | /usr/bin/perl -pe 's/&/&amp;/g;s/</&lt;/g;s/>/&gt;/g')
cat > "$work/window.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$window_label</string>
<key>ProgramArguments</key><array><string>$status_app/Contents/MacOS/applet</string></array>
<key>RunAtLoad</key><false/>
<key>LimitLoadToSessionType</key><string>Aqua</string></dict></plist>
EOF
/usr/bin/plutil -lint "$work/window.plist"
/usr/bin/install -d -m 755 /Library/LaunchAgents
/usr/bin/install -o root -g wheel -m 644 "$work/window.plist" "$window_plist"
console_uid=$(/usr/bin/stat -f %u /dev/console)
if [ "$console_uid" -ne 0 ]; then
  # Remove this monitor's older per-user launch override, if installed during upgrade.
  console_user=$(/usr/bin/stat -f %Su /dev/console)
  console_dir=$(/usr/bin/dscl . -read "/Users/$console_user" NFSHomeDirectory | /usr/bin/sed 's/^NFSHomeDirectory: //')
  if [ -n "$console_dir" ] && [ "$console_dir" != / ]; then
    # Very old installs also ran a per-user copy of the root monitor; it duplicated polling.
    /bin/rm -f "$console_dir/Library/LaunchAgents/$window_label.plist" "$console_dir/Library/LaunchAgents/$label.plist"
  fi
  /bin/launchctl bootout "gui/$console_uid/$label" 2>/dev/null || true
  /bin/launchctl bootout "gui/$console_uid/$window_label" 2>/dev/null || true
  /bin/launchctl asuser "$console_uid" /usr/bin/sudo -u "#$console_uid" /bin/launchctl bootstrap "gui/$console_uid" "$window_plist"
fi
echo 'Native status window installed; opens for print jobs, stays closed at login.'

# Shared user watcher survives Cmd+Q without keeping any status app alive.
watcher="$source_dir/mac_status_watch.pl"
watcher_sha=8ec5b1dcfab2211706c198daa23e387f7f401562491463cd5445104b443f22e9
if [ ! -f "$watcher" ]; then
  watcher="$work/mac_status_watch.pl"
  /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 \
    https://raw.githubusercontent.com/thientranvan/esp32_printer_canon_3300/64bfdda1888fb39416cf72b8959a81fce402d470/mac_status_watch.pl -o "$watcher"
fi
[ "$(/usr/bin/shasum -a 256 "$watcher" | /usr/bin/cut -d' ' -f1)" = "$watcher_sha" ] || { echo 'Status watcher checksum mismatch.' >&2; exit 1; }
/usr/bin/perl "$watcher" --self-test
/usr/bin/install -o root -g wheel -m 644 "$watcher" "$target_dir/mac_status_watch.pl"
watcher_label=com.esp32printer.status-watcher
watcher_plist=/Library/LaunchAgents/$watcher_label.plist
cat > "$work/watcher.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$watcher_label</string>
<key>ProgramArguments</key><array><string>/usr/bin/perl</string><string>$target_dir/mac_status_watch.pl</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>10</integer><key>LimitLoadToSessionType</key><string>Aqua</string></dict></plist>
EOF
/usr/bin/plutil -lint "$work/watcher.plist"
/usr/bin/install -o root -g wheel -m 644 "$work/watcher.plist" "$watcher_plist"
if [ "$console_uid" -ne 0 ]; then
  if [ -n "${console_dir:-}" ] && [ "$console_dir" != / ]; then
    /bin/rm -f "$console_dir/Library/LaunchAgents/$watcher_label.plist"
  fi
  /bin/launchctl asuser "$console_uid" /usr/bin/sudo -u "#$console_uid" /bin/launchctl bootout "gui/$console_uid/$watcher_label" 2>/dev/null || true
  /bin/launchctl asuser "$console_uid" /usr/bin/sudo -u "#$console_uid" /bin/launchctl bootstrap "gui/$console_uid" "$watcher_plist"
fi
echo 'Shared status watcher installed; new jobs reopen status windows after Quit.'
