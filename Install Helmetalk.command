#!/bin/bash
# Helmetalk one-click installer.
#
# Double-click this file in Finder. It builds Helmetalk and installs it on every
# iPhone paired with this Mac (USB, or Wi-Fi once paired). With a free Apple ID the
# app stops opening 7 days after it was signed; run this again to renew it.
#
#   ./Install\ Helmetalk.command            build + install now
#   ./Install\ Helmetalk.command --auto-on  also renew automatically (checks daily)
#   ./Install\ Helmetalk.command --auto-off stop automatic renewal
#   ./Install\ Helmetalk.command --status   show devices and expiry
#   ONLY_DEVICE=Sanghita ./Install\ Helmetalk.command   install on matching phones only
#   ./Install\ Helmetalk.command --youtube-key   set the YouTube API key used for song search

set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
STATE="$HOME/Library/Application Support/Helmetalk-Installer"
CONFIG="$STATE/config"
LOG="$STATE/install.log"
AGENT_ID="com.helmetalk.installer"
AGENT="$HOME/Library/LaunchAgents/$AGENT_ID.plist"
BUILD="$ROOT/build"
APP="$BUILD/Build/Products/Release-iphoneos/Helmetalk.app"
RENEW_DAYS=2          # automatic mode renews when fewer days than this remain
MODE="${1:-install}"

mkdir -p "$STATE"
AUTO=false; [[ "$MODE" == "--auto" ]] && AUTO=true

say()  { printf '\033[1;35m▸\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!\033[0m %s\n' "$*"; }
notify() { osascript -e "display notification \"$1\" with title \"Helmetalk\"" >/dev/null 2>&1 || true; }
die() {
    printf '\033[1;31m✗\033[0m %s\n' "$*"
    $AUTO && notify "$*"
    $AUTO || { echo; read -r -p "Press Return to close." _ || true; }
    exit 1
}
finish() { $AUTO || { echo; read -r -p "Press Return to close." _ || true; }; exit "${1:-0}"; }

# ── Automatic renewal on/off ────────────────────────────────────────────────
if [[ "$MODE" == "--auto-on" ]]; then
    cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$AGENT_ID</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$ROOT/Install Helmetalk.command</string><string>--auto</string></array>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>20</integer><key>Minute</key><integer>0</integer></dict>
  <key>RunAtLoad</key><false/>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
EOF
    launchctl bootout "gui/$(id -u)/$AGENT_ID" >/dev/null 2>&1 || true
    launchctl bootstrap "gui/$(id -u)" "$AGENT" && ok "Automatic renewal is on: checked every day at 20:00, renewed when under $RENEW_DAYS days remain."
    say "Phones must be reachable then: plugged in, or on the same Wi-Fi with 'Connect via network' enabled."
    MODE=install
elif [[ "$MODE" == "--auto-off" ]]; then
    launchctl bootout "gui/$(id -u)/$AGENT_ID" >/dev/null 2>&1 || true
    rm -f "$AGENT"
    ok "Automatic renewal is off."
    finish 0
fi

$AUTO && echo "── $(date) ──"

# ── Xcode ───────────────────────────────────────────────────────────────────
XCODE_APP="${XCODE_APP:-}"
if [[ -z "$XCODE_APP" ]]; then
    for c in /Applications/Xcode.app /Applications/Xcode-beta.app; do [[ -d "$c" ]] && XCODE_APP="$c" && break; done
    [[ -z "$XCODE_APP" ]] && XCODE_APP="$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | head -1)"
fi
if [[ -z "$XCODE_APP" || ! -d "$XCODE_APP" ]]; then
    $AUTO || open "macappstores://apps.apple.com/app/xcode/id497799835"
    die "Xcode is not installed. Install it from the App Store, open it once, then run this again."
fi
export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
XB="$DEVELOPER_DIR/usr/bin/xcodebuild"

if ! "$XB" -checkFirstLaunchStatus >/dev/null 2>&1 || ! "$XB" -version >/dev/null 2>&1; then
    $AUTO && die "Xcode needs its one-time setup. Double-click 'Install Helmetalk.command' once."
    say "Finishing Xcode's one-time setup. This accepts the Xcode licence and asks for your Mac password."
    sudo "$XB" -license accept && sudo "$XB" -runFirstLaunch || die "Xcode setup failed."
fi
if ! "$XB" -showsdks 2>/dev/null | grep -q iphoneos; then
    say "Downloading the iOS platform for Xcode (one time)…"
    "$XB" -downloadPlatform iOS || die "Couldn't download the iOS platform. Open Xcode › Settings › Components."
fi

# ── Team and bundle id ──────────────────────────────────────────────────────
TEAM_ID=""; BUNDLE_ID=""; YOUTUBE_API_KEY=""
[[ -f "$CONFIG" ]] && source "$CONFIG"

# Song search uses the YouTube Data API. The key stays on this Mac, never in git.
if [[ "$MODE" == "--youtube-key" ]] || { ! $AUTO && [[ -z "$YOUTUBE_API_KEY" && ! -f "$STATE/youtube-key-skipped" ]]; }; then
    say "Song search needs a YouTube Data API key (free, from console.cloud.google.com)."
    read -r -s -p "Paste it here (input hidden), or press Return to skip: " key || key=""; echo
    if [[ "$key" =~ ^[A-Za-z0-9_-]{30,60}$ ]]; then YOUTUBE_API_KEY="$key"; ok "Key saved."
    elif [[ -n "$key" ]]; then warn "That doesn't look like an API key; skipped."
    else touch "$STATE/youtube-key-skipped"; fi
    MODE=install
fi

find_team() {
    # 1) Teams Xcode knows from Settings › Accounts (personal/free team preferred)
    defaults export com.apple.dt.Xcode - 2>/dev/null | /usr/bin/python3 -c '
import plistlib, sys
try: d = plistlib.loads(sys.stdin.buffer.read())
except Exception: sys.exit()
teams = []
for key in ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"):
    for v in (d.get(key) or {}).values():
        teams += v if isinstance(v, list) else [v]
teams = [t for t in teams if isinstance(t, dict) and t.get("teamID")]
teams.sort(key=lambda t: not t.get("isFreeProvisioningTeam", False))
print(teams[0]["teamID"] if teams else "")'
}
find_team_from_cert() {
    security find-certificate -a -c "Apple Development" -p 2>/dev/null \
        | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1
}

[[ -z "$TEAM_ID" ]] && TEAM_ID="$(find_team)"
[[ -z "$TEAM_ID" ]] && TEAM_ID="$(find_team_from_cert)"
if [[ -z "$TEAM_ID" ]]; then
    $AUTO && die "No Apple ID in Xcode. Run 'Install Helmetalk.command' once by hand."
    warn "Xcode has no Apple ID yet."
    say  "In Xcode: Settings › Accounts › + › Apple ID, and sign in. A free Apple ID works."
    say  "Then select your (Personal) Team › Manage Certificates… › + › Apple Development › Done."
    open -a "$XCODE_APP"
    read -r -p "Press Return once you've done both… " _ || true
    TEAM_ID="$(find_team)"; [[ -z "$TEAM_ID" ]] && TEAM_ID="$(find_team_from_cert)"
    [[ -z "$TEAM_ID" ]] && read -r -p "Team ID (10 characters, shown in Settings › Accounts): " TEAM_ID
    [[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "That isn't a valid Team ID."
fi
# Free accounts need a bundle id unique to the team.
[[ -z "$BUNDLE_ID" ]] && BUNDLE_ID="com.helmetalk.$(echo "$TEAM_ID" | tr 'A-Z' 'a-z')"
( umask 077; printf 'TEAM_ID=%q\nBUNDLE_ID=%q\nYOUTUBE_API_KEY=%q\n' "$TEAM_ID" "$BUNDLE_ID" "$YOUTUBE_API_KEY" > "$CONFIG" )

# ── Devices ─────────────────────────────────────────────────────────────────
JSON="$(mktemp -t helmetalk)"; trap 'rm -f "$JSON"' EXIT
xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1 || die "Couldn't list devices (devicectl failed)."
# Lines: identifier<TAB>udid<TAB>name<TAB>developerMode<TAB>reachable
DEVICES="$(/usr/bin/python3 - "$JSON" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1])).get("result", {}).get("devices", []):
    hw, cp, dp = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality", "physical") != "physical": continue
    reachable = cp.get("pairingState") == "paired" and cp.get("tunnelState") != "unavailable"
    print("\t".join([d.get("identifier", ""), hw.get("udid", ""), dp.get("name", "iPhone"),
                     str(dp.get("developerModeStatus", "unknown")), "yes" if reachable else "no"]))
PY
)"

expiry_days() {  # days left on the profile inside a built app; empty if unknown
    [[ -f "$1/embedded.mobileprovision" ]] || return
    local exp; exp="$(security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null)"
    [[ -z "$exp" ]] && return
    /usr/bin/python3 -c "import datetime as d,sys; e=d.datetime.fromisoformat(sys.argv[1].replace('Z','+00:00')); print(round((e-d.datetime.now(d.timezone.utc)).total_seconds()/86400,1))" "$exp"
}

if [[ "$MODE" == "--status" ]]; then
    say "Team $TEAM_ID, bundle id $BUNDLE_ID"
    left="$(expiry_days "$APP")"; [[ -n "$left" ]] && say "Last build expires in $left days."
    [[ -z "$DEVICES" ]] && warn "No iPhones paired with this Mac."
    while IFS=$'\t' read -r _ _ name dev reach; do
        [[ -n "$name" ]] && echo "   • $name  (reachable: $reach, developer mode: $dev)"
    done <<< "$DEVICES"
    launchctl print "gui/$(id -u)/$AGENT_ID" >/dev/null 2>&1 && say "Automatic renewal: on" || say "Automatic renewal: off"
    finish 0
fi

if $AUTO; then
    left="$(expiry_days "$APP")"
    if [[ -n "$left" ]] && /usr/bin/python3 -c "import sys; sys.exit(0 if float(sys.argv[1]) >= $RENEW_DAYS else 1)" "$left"; then
        echo "Still valid for $left days. Nothing to do."; exit 0
    fi
fi

READY=(); while IFS=$'\t' read -r ident udid name dev reach; do
    [[ -z "$ident" ]] && continue
    # ONLY_DEVICE="part of a name" limits the install to matching phones.
    [[ -n "${ONLY_DEVICE:-}" && "$name" != *"$ONLY_DEVICE"* ]] && continue
    if [[ "$reach" != yes ]]; then warn "$name isn't reachable (plug it in or join the same Wi-Fi)."; continue; fi
    [[ "$dev" == "disabled" ]] && warn "$name: turn on Settings › Privacy & Security › Developer Mode, then restart it."
    READY+=("$ident|$udid|$name")
done <<< "$DEVICES"

if [[ ${#READY[@]} -eq 0 ]]; then
    die "No iPhone found. Plug one in with a cable, unlock it and tap 'Trust This Computer', then run this again."
fi

# ── Build (fresh profile each time so the 7 days restart) ──────────────────
for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    [[ -d "$dir" ]] || continue
    for p in "$dir"/*.mobileprovision "$dir"/*.provisionprofile; do
        [[ -f "$p" ]] || continue
        # Set aside (not deleted) so a failed build can put them back.
        security cms -D -i "$p" 2>/dev/null | grep -q "<string>$TEAM_ID.$BUNDLE_ID</string>" \
            && mkdir -p "$STATE/profiles-backup" && mv -f "$p" "$STATE/profiles-backup/" && echo "$dir" > "$STATE/profiles-backup/.from"
    done
done
restore_profiles() {
    local from; from="$(cat "$STATE/profiles-backup/.from" 2>/dev/null)"
    [[ -n "$from" ]] && mv -f "$STATE/profiles-backup/"*provision* "$from/" 2>/dev/null
    rm -rf "$STATE/profiles-backup"
}

# Newest cached profile for this app that is valid for > 2 hours and lists every given device.
find_valid_profile() {
    local dir p
    for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
        for p in "$dir"/*.mobileprovision; do [[ -f "$p" ]] && echo "$p"; done
    done | /usr/bin/python3 -c '
import plistlib, subprocess, sys, datetime as dt
want, appid = set(sys.argv[2:]), sys.argv[1]
best = None
for path in sys.stdin.read().split("\n"):
    if not path: continue
    try:
        raw = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True).stdout
        p = plistlib.loads(raw)
    except Exception: continue
    if p.get("Entitlements", {}).get("application-identifier") != appid: continue
    exp = p["ExpirationDate"].replace(tzinfo=dt.timezone.utc)
    if (exp - dt.datetime.now(dt.timezone.utc)).total_seconds() < 7200: continue
    if not want.issubset(set(p.get("ProvisionedDevices", []))): continue
    if best is None or exp > best[0]: best = (exp, path)
print(best[1] if best else "")' "$TEAM_ID.$BUNDLE_ID" "$@"
}

# Build unsigned, embed the profile and sign with the matching development certificate.
sign_with_profile() {
    local profile="$1" ent="$STATE/entitlements.plist" ident
    "$XB" -project "$ROOT/Helmetalk.xcodeproj" -scheme Helmetalk -configuration Release \
        -destination generic/platform=iOS -derivedDataPath "$BUILD" \
        PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CODE_SIGNING_ALLOWED=NO YOUTUBE_API_KEY="$YOUTUBE_API_KEY" \
        build >> "$STATE/build.log" 2>&1 || return 1
    cp "$profile" "$APP/embedded.mobileprovision" || return 1
    security cms -D -i "$profile" | plutil -extract Entitlements xml1 -o "$ent" - || return 1
    # The profile allows "TEAM.*"; the app itself must name a concrete group, as Xcode does.
    plutil -replace keychain-access-groups -json "[\"$TEAM_ID.$BUNDLE_ID\"]" "$ent" || return 1
    ident="$(security find-identity -p codesigning | awk '/Apple Development/{print $2; exit}')"
    [[ -n "$ident" ]] || return 1
    codesign --force --sign "$ident" --entitlements "$ent" --timestamp=none --generate-entitlement-der "$APP" >> "$STATE/build.log" 2>&1
}

DEST_ARGS=(); for d in "${READY[@]}"; do IFS='|' read -r _ udid _ <<< "$d"; DEST_ARGS+=(-destination "id=$udid"); done

say "Building Helmetalk for ${#READY[@]} device(s)…"
if ! "$XB" -project "$ROOT/Helmetalk.xcodeproj" -scheme Helmetalk -configuration Release \
        "${DEST_ARGS[@]}" -derivedDataPath "$BUILD" \
        -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
        DEVELOPMENT_TEAM="$TEAM_ID" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CODE_SIGN_STYLE=Automatic \
        YOUTUBE_API_KEY="$YOUTUBE_API_KEY" \
        build > "$STATE/build.log" 2>&1; then
    restore_profiles
    if grep -qE "No Accounts|missing Xcode-Username|session has expired|sign in" "$STATE/build.log"; then
        # Xcode lost the Apple ID. If the current profile is still valid and covers these
        # phones, sign with it directly: the app installs now, only the 7 days don't restart.
        UDIDS=(); for d in "${READY[@]}"; do IFS='|' read -r _ udid _ <<< "$d"; UDIDS+=("$udid"); done
        PROFILE="$(find_valid_profile "${UDIDS[@]}")"
        if [[ -z "$PROFILE" ]] || ! sign_with_profile "$PROFILE"; then
            $AUTO || open -a "$XCODE_APP"
            die "Xcode is signed out of your Apple ID. Open Xcode › Settings › Accounts, sign in again (remove and re-add the account if it shows an error), then run this again."
        fi
        warn "Xcode is signed out of your Apple ID, so this install reuses the current signing (not renewed)."
        warn "Before it expires, sign in again in Xcode › Settings › Accounts so renewal works."
    else
        grep -E "error:" "$STATE/build.log" | sort -u | head -15
        die "Build failed. Full log: $STATE/build.log"
    fi
fi
rm -rf "$STATE/profiles-backup"
ok "Built."

# ── Install ─────────────────────────────────────────────────────────────────
FAILED=0; DONE=()
for d in "${READY[@]}"; do
    IFS='|' read -r ident _ name <<< "$d"
    say "Installing on ${name}…"
    if out="$(xcrun devicectl device install app --device "$ident" "$APP" 2>&1)"; then
        ok "Installed on $name."; DONE+=("$name")
    else
        FAILED=1; warn "Couldn't install on $name:"; echo "$out" | grep -iE "error|fail|locked|developer" | head -4
        echo "   Tips: unlock the phone; turn on Developer Mode; first time only, trust the developer in Settings › General › VPN & Device Management."
    fi
done

left="$(expiry_days "$APP")"
[[ -n "$left" ]] && say "This install keeps working for about $left days. Double-click this file again to renew."
$AUTO && [[ ${#DONE[@]} -gt 0 ]] && notify "Renewed on ${DONE[*]}."
finish $FAILED
