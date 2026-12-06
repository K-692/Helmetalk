#!/bin/bash
# Helmetalk one-click installer.
#
# Double-click this file in Finder. The first time, it asks which Apple ID (signing team)
# to use and which iPhones should get Helmetalk, and remembers your answers. Each later
# run builds the app and installs it on those iPhones. With a free Apple ID the app stops
# opening 7 days after it was signed; running this again (or --auto-on) renews it.
#
#   ./Install\ Helmetalk.command            build + install on your saved iPhones
#   ./Install\ Helmetalk.command --setup    choose the Apple ID and iPhones again
#   ./Install\ Helmetalk.command --auto-on  also renew automatically (checks daily)
#   ./Install\ Helmetalk.command --auto-off stop automatic renewal
#   ./Install\ Helmetalk.command --status   show your settings, iPhones and days left
#   ONLY_DEVICE=Name ./Install\ Helmetalk.command   this time, only phones whose name matches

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

# ── Saved settings ──────────────────────────────────────────────────────────
# TEAM_ID / BUNDLE_ID: who signs the app. APPLE_ID: shown in reminders only.
# DEVICE_UDIDS / DEVICE_NAMES: the iPhones to install on and keep renewed.
TEAM_ID=""; BUNDLE_ID=""; APPLE_ID=""; DEVICE_UDIDS=""; DEVICE_NAMES=""
[[ -f "$CONFIG" ]] && source "$CONFIG"
save_config() {
    ( umask 077; printf 'TEAM_ID=%q\nBUNDLE_ID=%q\nAPPLE_ID=%q\nDEVICE_UDIDS=%q\nDEVICE_NAMES=%q\n' \
        "$TEAM_ID" "$BUNDLE_ID" "$APPLE_ID" "$DEVICE_UDIDS" "$DEVICE_NAMES" > "$CONFIG" )
}

# Teams Xcode knows from Settings › Accounts, one per line: teamID<TAB>name (free/personal first).
list_teams() {
    defaults export com.apple.dt.Xcode - 2>/dev/null | /usr/bin/python3 -c '
import plistlib, sys
try: d = plistlib.loads(sys.stdin.buffer.read())
except Exception: sys.exit()
teams, seen = [], set()
for key in ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"):
    for v in (d.get(key) or {}).values():
        for t in (v if isinstance(v, list) else [v]):
            if isinstance(t, dict) and t.get("teamID") and t["teamID"] not in seen:
                seen.add(t["teamID"]); teams.append(t)
teams.sort(key=lambda t: not t.get("isFreeProvisioningTeam", False))
for t in teams: print(t["teamID"] + "\t" + t.get("teamName", "Team"))'
    security find-certificate -a -c "Apple Development" -p 2>/dev/null \
        | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1\tDevelopment certificate team/p' | head -1
}

choose_team() {
    say "Step 1 of 2: the Apple ID that signs Helmetalk"
    read -r -p "  Apple ID email (only used in reminders; press Return to skip): " APPLE_ID || APPLE_ID=""
    while true; do
        local teams; teams="$(list_teams | awk -F'\t' '!seen[$1]++')"
        if [[ -z "$teams" ]]; then
            warn "Xcode has no Apple ID yet."
            say  "In Xcode: Settings › Accounts › + › Apple ID${APPLE_ID:+ ($APPLE_ID)}, and sign in. A free Apple ID works."
            say  "Then select your (Personal) Team › Manage Certificates… › + › Apple Development › Done."
            open -a "$XCODE_APP"
            read -r -p "  Press Return once you've done both… " _ || true
            continue
        fi
        echo "  Signing teams on this Mac:"
        local n=0 line; local -a ids=()
        while IFS=$'\t' read -r tid tname; do n=$((n+1)); ids+=("$tid"); echo "    $n) $tname  [$tid]"; done <<< "$teams"
        echo "    a) Add another Apple ID in Xcode first"
        local pick; read -r -p "  Choose [1]: " pick || pick=""
        pick="${pick:-1}"
        if [[ "$pick" == a ]]; then
            say "In Xcode: Settings › Accounts › + › Apple ID, sign in, then add an Apple Development certificate."
            open -a "$XCODE_APP"; read -r -p "  Press Return when done… " _ || true; continue
        fi
        if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= n )); then
            local new="${ids[$((pick-1))]}"
            [[ "$new" != "$TEAM_ID" ]] && BUNDLE_ID=""     # a new team needs its own bundle id
            TEAM_ID="$new"; break
        fi
        warn "Please type one of the numbers."
    done
    # Free accounts need a bundle id unique to the team.
    [[ -z "$BUNDLE_ID" ]] && BUNDLE_ID="com.helmetalk.$(echo "$TEAM_ID" | tr 'A-Z' 'a-z')"
    ok "Signing with team $TEAM_ID (app id $BUNDLE_ID)."
}

# ── Devices ─────────────────────────────────────────────────────────────────
JSON="$(mktemp -t helmetalk)"; trap 'rm -f "$JSON"' EXIT
xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1 || die "Couldn't list devices (devicectl failed)."
# Lines: identifier<TAB>udid<TAB>name<TAB>developerMode<TAB>reachable
list_devices() {
    /usr/bin/python3 - "$JSON" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1])).get("result", {}).get("devices", []):
    hw, cp, dp = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality", "physical") != "physical": continue
    reachable = cp.get("pairingState") == "paired" and cp.get("tunnelState") != "unavailable"
    print("\t".join([d.get("identifier", ""), hw.get("udid", ""), dp.get("name", "iPhone"),
                     str(dp.get("developerModeStatus", "unknown")), "yes" if reachable else "no"]))
PY
}
DEVICES="$(list_devices)"


choose_devices() {
    say "Step 2 of 2: the iPhones that should get Helmetalk and be kept renewed"
    while true; do
        if [[ -z "$DEVICES" ]]; then
            warn "No iPhones are paired with this Mac yet."
            say  "Plug each iPhone in with a cable, unlock it and tap 'Trust This Computer'."
            read -r -p "  Press Return to look again… " _ || true
            xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1; DEVICES="$(list_devices)"; continue
        fi
        echo "  iPhones paired with this Mac:"
        local n=0; local -a udids=() names=()
        while IFS=$'\t' read -r _ udid name _ reach; do
            [[ -z "$udid" ]] && continue
            n=$((n+1)); udids+=("$udid"); names+=("$name")
            local mark=" "; [[ ",$DEVICE_UDIDS," == *",$udid,"* ]] && mark="✓"
            echo "    $n) $mark $name$([[ $reach == yes ]] || echo '  (not reachable right now)')"
        done <<< "$DEVICES"
        echo "    r) Refresh the list (after plugging in another iPhone)"
        local pick; read -r -p "  Which ones? Numbers separated by spaces or commas, or 'all' [all]: " pick || pick=""
        pick="${pick:-all}"
        if [[ "$pick" == r ]]; then
            xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1; DEVICES="$(list_devices)"; continue
        fi
        local -a chosen=() chosenNames=()
        if [[ "$pick" == all ]]; then chosen=("${udids[@]}"); chosenNames=("${names[@]}")
        else
            local ok_pick=true k
            for k in ${pick//,/ }; do
                if [[ "$k" =~ ^[0-9]+$ ]] && (( k >= 1 && k <= n )); then chosen+=("${udids[$((k-1))]}"); chosenNames+=("${names[$((k-1))]}")
                else ok_pick=false; fi
            done
            $ok_pick && [[ ${#chosen[@]} -gt 0 ]] || { warn "Please type numbers from the list."; continue; }
        fi
        DEVICE_UDIDS="$(IFS=,; echo "${chosen[*]}")"
        DEVICE_NAMES="$(IFS=,; echo "${chosenNames[*]}")"
        [[ ${#chosen[@]} -gt 3 ]] && warn "A free Apple ID can only sign for 3 devices; extra ones will fail."
        ok "Saved: ${DEVICE_NAMES//,/, }."
        break
    done
}

expiry_days() {  # days left on the profile inside a built app; empty if unknown
    [[ -f "$1/embedded.mobileprovision" ]] || return
    local exp; exp="$(security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null)"
    [[ -z "$exp" ]] && return
    /usr/bin/python3 -c "import datetime as d,sys; e=d.datetime.fromisoformat(sys.argv[1].replace('Z','+00:00')); print(round((e-d.datetime.now(d.timezone.utc)).total_seconds()/86400,1))" "$exp"
}

# ── First run, or --setup: choose the Apple ID team and the iPhones ─────────
if [[ "$MODE" == "--setup" ]] || [[ "$MODE" != "--status" && ( -z "$TEAM_ID" || -z "$DEVICE_UDIDS" ) ]]; then
    $AUTO && die "Helmetalk installer isn't set up yet. Double-click 'Install Helmetalk.command' once."
    [[ "$MODE" == "--setup" || -z "$TEAM_ID" ]] && choose_team
    choose_devices
    save_config
    [[ "$MODE" == "--setup" ]] && { read -r -p "Install on them now? [Y/n]: " now || now=""; [[ "$now" =~ ^[Nn] ]] && finish 0; }
    MODE=install
fi

if [[ "$MODE" == "--status" ]]; then
    say "Apple ID: ${APPLE_ID:-not given}  ·  team $TEAM_ID  ·  app id $BUNDLE_ID"
    say "Saved iPhones: ${DEVICE_NAMES//,/, }"
    left="$(expiry_days "$APP")"; [[ -n "$left" ]] && say "Last build expires in $left days."
    [[ -z "$DEVICES" ]] && warn "No iPhones paired with this Mac."
    while IFS=$'\t' read -r _ udid name dev reach; do
        [[ -z "$name" ]] && continue
        saved="  "; [[ ",$DEVICE_UDIDS," == *",$udid,"* ]] && saved="✓ "
        echo "   $saved$name  (reachable: $reach, developer mode: $dev)"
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

READY=(); FOUND=","; while IFS=$'\t' read -r ident udid name dev reach; do
    [[ -z "$ident" ]] && continue
    # Only the iPhones chosen in setup; ONLY_DEVICE="part of a name" narrows it further.
    [[ ",$DEVICE_UDIDS," == *",$udid,"* ]] || continue
    FOUND+="$udid,"
    [[ -n "${ONLY_DEVICE:-}" && "$name" != *"$ONLY_DEVICE"* ]] && continue
    if [[ "$reach" != yes ]]; then warn "$name isn't reachable (plug it in or join the same Wi-Fi)."; continue; fi
    [[ "$dev" == "disabled" ]] && warn "$name: turn on Settings › Privacy & Security › Developer Mode, then restart it."
    READY+=("$ident|$udid|$name")
done <<< "$DEVICES"

# Saved iPhones this Mac can't see at all (unpaired or forgotten).
IFS=',' read -r -a SAVED <<< "$DEVICE_UDIDS"; IFS=',' read -r -a SAVED_NAMES <<< "$DEVICE_NAMES"
for k in "${!SAVED[@]}"; do
    [[ "$FOUND" == *",${SAVED[$k]},"* ]] || warn "${SAVED_NAMES[$k]:-An iPhone} isn't paired with this Mac any more (plug it in once, or run --setup)."
done

if [[ ${#READY[@]} -eq 0 ]]; then
    die "None of your saved iPhones is reachable. Plug one in (or join the same Wi-Fi), unlock it, then run this again. To change the list: --setup"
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
        PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CODE_SIGNING_ALLOWED=NO \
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
        build > "$STATE/build.log" 2>&1; then
    restore_profiles
    if grep -qE "No Accounts|missing Xcode-Username|session has expired|sign in" "$STATE/build.log"; then
        # Xcode lost the Apple ID. If the current profile is still valid and covers these
        # phones, sign with it directly: the app installs now, only the 7 days don't restart.
        UDIDS=(); for d in "${READY[@]}"; do IFS='|' read -r _ udid _ <<< "$d"; UDIDS+=("$udid"); done
        PROFILE="$(find_valid_profile "${UDIDS[@]}")"
        if [[ -z "$PROFILE" ]] || ! sign_with_profile "$PROFILE"; then
            $AUTO || open -a "$XCODE_APP"
            die "Xcode is signed out of your Apple ID${APPLE_ID:+ ($APPLE_ID)}. Open Xcode › Settings › Accounts, sign in again (remove and re-add the account if it shows an error), then run this again."
        fi
        warn "Xcode is signed out of your Apple ID, so this install reuses the current signing (not renewed)."
        warn "Before it expires, sign in again${APPLE_ID:+ as $APPLE_ID} in Xcode › Settings › Accounts so renewal works."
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
