#!/bin/zsh
# Life on Azeroth price updater for macOS (port of LifeOnAzerothPrices.ps1)
# Flags: --once  --loop  --uninstall  --wow <path>  --region <xx>  --ruleset <name|0-3>

setopt EXTENDED_GLOB
unsetopt NOMATCH
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
zmodload zsh/datetime

VERSION='1.0.0'
SOURCE='https://raw.githubusercontent.com/asamahy/LifeOnAzerothUpdater-macOS/main/LifeOnAzerothPrices.sh'
BASE='https://github.com/sanredz/LifeOnAzeroth-Addon/releases/download/prices'
UA="LifeOnAzerothPrices/$VERSION" #user-agnet
APPNAME='Life on Azeroth Updater'
BUNDLE_ID='com.lifeonazeroth.updater'
DIR="$HOME/Library/Application Support/LifeOnAzeroth"
INI="$DIR/prices.ini"
STATUSF="$DIR/status"
LOCKDIR="$DIR/loop.lock"
CHECKNOW="$DIR/checknow"
NQUEUE="$DIR/notify.queue"
LOOP_LABEL="$BUNDLE_ID.loop"
LOOP_PLIST="$DIR/loop.plist"
NTRIGGER="$DIR/notify-trigger"
LOGDIR="$HOME/Library/Logs/LifeOnAzeroth"
LOG="$LOGDIR/prices.log"
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
SELF=${0:A}
APP=''
[[ $SELF == *.app/Contents/Resources/* ]] && APP="${SELF%%.app/*}.app"
SETS=('PvP' 'Normal' 'Roleplay' 'Roleplay PvP')
REGIONS=(us eu kr tw)

typeset -A S ST KV
typeset -a PPATHS PNAMES
RESULT='' KIND='' EFF_REGION='' EFF_RS='' WHEN='' ASKED=0 STATUS_CACHE=''

# ---------------------------------------------------------------- settings

load_kv() {
  KV=()
  [[ -f $1 ]] || return 0
  local line k v
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == *=* ]] || continue
    k=${line%%=*}; v=${line#*=}
    k=${k##[[:space:]]#}; k=${k%%[[:space:]]#}
    v=${v##[[:space:]]#}; v=${v%%[[:space:]]#}
    [[ -n $k ]] && KV[$k]=$v
  done < "$1"
  return 0
}

load_settings() { load_kv "$INI"; S=("${(@kv)KV}"); }
load_status()   { load_kv "$STATUSF"; ST=("${(@kv)KV}"); }

save_settings() {
  mkdir -p "$DIR"
  local tmp="$INI.tmp.$$" k
  { for k in ${(ko)S}; do print -r -- "$k=${S[$k]}"; done } > "$tmp" && mv -f "$tmp" "$INI"
}

set_setting() { load_settings; S[$1]=$2; save_settings; }
del_setting() { load_settings; unset "S[$1]"; save_settings; }
cfg()         { print -r -- "${S[$1]:-$2}"; }

log_msg() {
  mkdir -p "$LOGDIR" 2>/dev/null
  if [[ -f $LOG ]] && (( $(stat -f%z "$LOG") > 204800 )); then rm -f "$LOG"; fi
  print -r -- "$(strftime '%Y-%m-%d %H:%M' $EPOCHSECONDS)  $1" >> "$LOG"
}

touch_check() { mkdir -p "$DIR"; : > "$CHECKNOW"; }

# ---------------------------------------------------------------- game folder / detection

get_forever() {
  local root=${1%%/#}
  [[ -n $root ]] || return 1
  if [[ ${root:t} == _forever_ && -d $root ]]; then print -r -- "$root"; return 0; fi
  if [[ -d $root/_forever_ ]]; then print -r -- "$root/_forever_"; return 0; fi
  return 1
}

norm_root() {
  local r=${1%%/#}
  [[ ${r:t} == _forever_ ]] && r=${r:h}
  print -r -- "$r"
}

refresh_procs() {
  PPATHS=("${(@f)$(ps -axo comm= 2>/dev/null)}")
  PNAMES=()
  local p b
  for p in $PPATHS; do
    b=${p:t}
    PNAMES+=("${(L)b}")
  done
}

proc_running() {
  local n wp=$1
  local -a names
  names=(${(s:|:)wp})
  for n in $names; do
    n=${(L)n}
    (( ${PNAMES[(Ie)$n]} )) && return 0
  done
  return 1
}

wow_running() { proc_running "$(cfg wow_process 'World of Warcraft|Wow')"; }

find_wow() {
  refresh_procs
  local wp p b d c
  local -a want
  wp=$(cfg wow_process 'World of Warcraft|Wow')
  want=(${(s:|:)wp})
  want=("${(@L)want}")
  for p in $PPATHS; do
    b=${p:t}; b=${(L)b}
    (( ${want[(Ie)$b]} )) || continue
    d=${p:h}
    while [[ -n $d && $d != / && $d != . ]]; do
      if get_forever "$d" >/dev/null; then print -r -- "$(norm_root "$d")"; return 0; fi
      d=${d:h}
    done
  done
  local -a bases
  local r sub parent
  bases=(/ /Applications "$HOME/Applications" "$HOME" /Users/Shared /Volumes/*(N/))
  for r in $bases; do
    for sub in '' Applications Games Battle.net Blizzard; do
      parent=${r%/}${sub:+/$sub}
      [[ -n $parent ]] || parent=/
      for c in "$parent"/World\ of\ Warcraft*(N/); do
        if get_forever "$c" >/dev/null; then print -r -- "$(norm_root "$c")"; return 0; fi
      done
    done
  done
  return 1
}

in_regions() { [[ -n $1 ]] && (( ${REGIONS[(Ie)$1]} )); }

detect_region() {
  local cfgf="$1/WTF/Config.wtf" line v
  local re='^[[:space:]]*set portal "?([a-z]+)"?'
  if [[ -f $cfgf ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      line=${line:l}
      if [[ $line =~ $re ]]; then
        v=${(L)match[1]}
        if in_regions "$v"; then print -r -- "$v"; return 0; fi
      fi
    done < "$cfgf"
  fi
  print -r -- us
}

# prints the first ["<table>"] = { ... } block (up to the first closing brace), without its header
lua_table_body() {
  tr '\r\n' '  ' < "$1" \
    | grep -oiE '\["'"$2"'"\][[:space:]]*=[[:space:]]*\{[^}]*\}' \
    | head -n 1 \
    | sed 's/^[^{]*{//'
}

detect_ruleset() {
  local acc="$1/WTF/Account" f k i
  local -a idx
  idx=()
  if [[ -d $acc ]]; then
    while IFS= read -r f; do
      for k in ${(f)"$(lua_table_body "$f" houses | grep -oiE '\["[0-3][AHB]"\]')"}; do
        idx+=(${k[3]})
      done
      for k in ${(f)"$(lua_table_body "$f" rulesets | grep -oE '\["[^"]+"\]')"}; do
        k=${k[3,-3]}
        i=${SETS[(ie)$k]}
        (( i <= ${#SETS} )) && idx+=($(( i - 1 )))
      done
    done < <(find "$acc" -name 'LifeOnAzeroth_Market.lua' -type f 2>/dev/null)
  fi
  idx=(${(on)idx})
  print -r -- "${idx[1]:-0}"
}

eff_region() {
  local r=${S[region]}
  if in_regions "$r"; then print -r -- "$r"; else detect_region "$1"; fi
}

eff_ruleset() {
  if [[ ${S[ruleset]} == [0-3] ]]; then print -r -- "${S[ruleset]}"; else detect_ruleset "$1"; fi
}

# ---------------------------------------------------------------- network / update

fetch() { curl -fsSL --connect-timeout 15 --max-time 120 -A "$UA" -o "$2" "$1" 2>/dev/null; }

is_offline() { case $1 in 6|7|28) return 0 ;; esac; return 1; }

_update() {
  local force=$1 tmpd=$2
  local forever region rs built v latest have datadir file tmp hd iface mtoc line tocpath when rc
  RESULT=''; KIND=error
  load_settings
  forever=$(get_forever "${S[wow]}") || {
    RESULT="Can't find World of Warcraft: Forever. Choose the game folder from the menu, or run with --wow '/Applications/World of Warcraft'."
    return 1
  }
  region=$(eff_region "$forever")
  rs=$(eff_ruleset "$forever")
  EFF_REGION=$region; EFF_RS=$rs

  fetch "$BASE/latest.json" "$tmpd/latest.json"; rc=$?
  if (( rc )); then
    if is_offline $rc; then KIND=offline; RESULT='No connection.'
    else RESULT="Could not download prices (curl error $rc)."; fi
    return 1
  fi
  if [[ "$(head -c 1 "$tmpd/latest.json")" != '{' ]]; then
    RESULT='The price list could not be read. Trying again later.'
    return 1
  fi
  built=$(plutil -extract "$region.built" raw -o - "$tmpd/latest.json" 2>/dev/null); rc=$?
  if (( rc )); then
    KIND=info; RESULT="No prices for ${(U)region} yet."; return 0
  fi
  v=$(plutil -extract "$region.v" raw -o - "$tmpd/latest.json" 2>/dev/null) || v=''
  latest=$(plutil -extract "$region.latest" raw -o - "$tmpd/latest.json" 2>/dev/null) || latest=''
  latest=${latest%%.*}

  datadir="$forever/Interface/AddOns/LifeOnAzeroth_Data"
  file="$datadir/Data.lua"
  have="$region-$rs-$built"
  if (( ! force )) && [[ ${S[have]} == "$have" && -f $file ]] && (( $(stat -f%z "$file") > 1000 )); then
    KIND=uptodate; RESULT='Up to date'; return 0
  fi

  mkdir -p "$datadir" "$DIR" 2>/dev/null || { RESULT="Can't write to $datadir"; return 1; }
  fetch "$BASE/Data-$region-$rs.lua.gz" "$tmpd/Data.lua.gz"; rc=$?
  if (( rc )); then
    if is_offline $rc; then KIND=offline; RESULT='No connection.'
    else RESULT="Could not download prices (curl error $rc)."; fi
    return 1
  fi
  tmp="$file.tmp"
  if ! gunzip -c "$tmpd/Data.lua.gz" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; RESULT='The downloaded price file looks broken. Trying again later.'; return 1
  fi
  hd=$(head -c 12 "$tmp")
  if [[ $hd != 'LOA_DATA = {' ]]; then
    rm -f "$tmp"; RESULT='The downloaded price file looks broken. Trying again later.'; return 1
  fi
  mv -f "$tmp" "$file" || { RESULT="Can't write to $file"; return 1; }

  iface='## Interface: 11509'
  mtoc="$forever/Interface/AddOns/LifeOnAzeroth_Market/LifeOnAzeroth_Market.toc"
  if [[ -f $mtoc ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      if [[ $line == '## Interface:'* ]]; then
        line=${line##[[:space:]]#}; line=${line%%[[:space:]]#}
        iface=$line; break
      fi
    done < "$mtoc"
  fi
  {
    print -r -- "$iface"
    print -r -- '## Title: Life on Azeroth: |cffffe08aData|r'
    print -r -- '## Notes: Auction house prices for the Life on Azeroth Market, kept up to date by the Life on Azeroth price updater.'
    print -r -- '## Author: sanredz'
    print -r -- "## Version: $v"
    print -r -- ''
    print -r -- 'Data.lua'
  } > "$tmpd/toc"
  tocpath="$datadir/LifeOnAzeroth_Data.toc"
  if [[ ! -f $tocpath ]] || ! cmp -s "$tmpd/toc" "$tocpath"; then cp "$tmpd/toc" "$tocpath"; fi

  set_setting have "$have"
  # <-> is a zsh numeric range glob. <x-y> matches any integer from x to y, and leaving both out matches any non-negative integer (one or more digits, no sign, no decimals).
  # So [[ $latest == <-> ]] is true only when $latest is purely digits, such as 1765459200. It's false for an empty string, -5, 12.5, or abc.
  if [[ $latest == <-> ]]; then when=$(strftime '%a %H:%M' $latest); else when=$(strftime '%a %H:%M' $EPOCHSECONDS); fi
  WHEN=$when
  KIND=installed
  RESULT="New prices: ${(U)region} ${SETS[$(( rs + 1 ))]}, from $when. Type /reload in game."
  return 0
}

update_prices() {
  local t rc
  t=$(mktemp -d "${TMPDIR:-/tmp}/loa.XXXXXX") || { RESULT="Can't create a temp folder."; KIND=error; return 1; }
  _update "${1:-0}" "$t"; rc=$?
  rm -rf "$t"
  return $rc
}

# ---------------------------------------------------------------- notifications / dialogs

# Notifications go through the Platypus wrapper (NOTIFICATION:title|text on stdout). The loop has no
# access to the wrapper's stdout, so it queues the text and makes the app run the script once by
# "opening" the notify-trigger folder (the app accepts folders as dropped items); that run prints
# the queued lines. Any menu click drains the queue too. -g keeps the game in the foreground.
notify() {
  mkdir -p "$DIR" "$NTRIGGER"
  print -r -- "${1//$'\n'/ }" >> "$NQUEUE"
  [[ -n $APP ]] && /usr/bin/open -g -a "$APP" "$NTRIGGER" >/dev/null 2>&1
  return 0
}

drain_notifications() {
  [[ -s $NQUEUE ]] || return 0
  local tmp="$NQUEUE.$$" line
  mv -f "$NQUEUE" "$tmp" 2>/dev/null || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -n "${line}" ]] && print -r -- "NOTIFICATION:Life on Azeroth Updater|${line}"
  done < "$tmp"
  rm -f "$tmp"
  return 0
}
notify_ok()  { [[ $(cfg notify all) == all ]] && notify "$1"; return 0; }
notify_err() { [[ $(cfg notify all) != off ]] && notify "$1"; return 0; }

alert() {
  osascript -e 'on run argv' -e 'activate' -e 'display dialog (item 1 of argv) with title (item 2 of argv) buttons {"OK"} default button "OK"' -e 'end run' "$1" "$APPNAME" >/dev/null 2>&1
}

pick_folder() {
  local def=$1
  [[ -d $def ]] || def=/Applications
  osascript -e 'on run argv' -e 'activate' -e 'try' \
    -e 'return POSIX path of (choose folder with prompt (item 1 of argv) default location (POSIX file (item 2 of argv)))' \
    -e 'on error' -e 'return ""' -e 'end try' -e 'end run' \
    'Choose your World of Warcraft folder (the one that contains _forever_)' "$def" 2>/dev/null
}

# ---------------------------------------------------------------- loop control

loop_alive() {
  [[ $1 == <-> ]] && kill -0 $1 2>/dev/null && [[ "$(ps -p $1 -o command= 2>/dev/null)" == *--loop* ]]
}

stop_loop() {
  local pid=''
  [[ -f $LOCKDIR/pid ]] && pid=$(<"$LOCKDIR/pid")
  launchctl bootout "gui/$UID/$LOOP_LABEL" >/dev/null 2>&1
  loop_alive "$pid" && kill $pid 2>/dev/null
  local line p
  for line in ${(f)"$(ps -axo pid=,command= 2>/dev/null)"}; do
    p=${${line##[[:space:]]#}%%[[:space:]]*}
    [[ $p == <-> && $p != $$ && $line == *"$SELF --loop"* ]] && kill $p 2>/dev/null
  done
  rm -rf "$LOCKDIR"
  return 0
}

write_loop_plist() {   # $1 = output file
  local a
  {
    print -r -- '<?xml version="1.0" encoding="UTF-8"?>'
    print -r -- '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    print -r -- '<plist version="1.0"><dict>'
    print -r -- "<key>Label</key><string>$LOOP_LABEL</string>"
    print -r -- '<key>ProgramArguments</key><array>'
    for a in /bin/zsh "$SELF" --loop; do
      a=${a//&/&amp;}; a=${a//</&lt;}; a=${a//>/&gt;}
      print -r -- "<string>$a</string>"
    done
    print -r -- '</array>'
    print -r -- '<key>RunAtLoad</key><true/>'
    print -r -- '<key>StandardOutPath</key><string>/dev/null</string>'
    print -r -- '<key>StandardErrorPath</key><string>/dev/null</string>'
    print -r -- '</dict></plist>'
  } > "$1"
}

# Starts the background loop if it is not running. Inside the app it runs as its own launchd job
# (label $LOOP_LABEL), so it does not depend on the Platypus process tree.
ensure_loop() {
  local pid=''
  [[ -f $LOCKDIR/pid ]] && pid=$(<"$LOCKDIR/pid")
  loop_alive "$pid" && return 0
  mkdir -p "$DIR"
  if [[ -n $APP ]]; then
    write_loop_plist "$LOOP_PLIST.new"
    if [[ -f $LOOP_PLIST ]] && ! cmp -s "$LOOP_PLIST.new" "$LOOP_PLIST"; then
      launchctl bootout "gui/$UID/$LOOP_LABEL" >/dev/null 2>&1
    fi
    mv -f "$LOOP_PLIST.new" "$LOOP_PLIST"
    if launchctl print "gui/$UID/$LOOP_LABEL" >/dev/null 2>&1; then
      launchctl kickstart "gui/$UID/$LOOP_LABEL" >/dev/null 2>&1 && return 0
    else
      launchctl bootstrap "gui/$UID" "$LOOP_PLIST" >/dev/null 2>&1 && return 0
    fi
  fi
  /bin/zsh "$SELF" --loop </dev/null >/dev/null 2>&1 &!
  return 0
}

acquire_lock() {
  mkdir -p "$DIR" 2>/dev/null
  local old=''
  if mkdir "$LOCKDIR" 2>/dev/null; then print -r -- $$ > "$LOCKDIR/pid"; return 0; fi
  [[ -f $LOCKDIR/pid ]] && old=$(<"$LOCKDIR/pid")
  loop_alive "$old" && return 1
  rm -rf "$LOCKDIR"
  mkdir "$LOCKDIR" 2>/dev/null || return 1
  print -r -- $$ > "$LOCKDIR/pid"
}

loop_cleanup() {
  [[ -f $LOCKDIR/pid && "$(<"$LOCKDIR/pid")" == "$$" ]] && rm -rf "$LOCKDIR"
  return 0
}

ensure_wow() {
  get_forever "${S[wow]}" >/dev/null && return 0
  local root
  root=$(find_wow)
  if [[ -n $root ]]; then set_setting wow "$root"; load_settings; return 0; fi
  if (( ! ASKED )); then
    ASKED=1
    root=$(pick_folder '/Applications/World of Warcraft')
    if [[ -n $root ]]; then
      if get_forever "$root" >/dev/null; then
        set_setting wow "$(norm_root "$root")"; load_settings; return 0
      fi
      alert "That folder doesn't contain _forever_."
    fi
  fi
  return 1
}

write_status() {
  local out
  out="state=$1"$'\n'"last=$2"$'\n'"next=$3"$'\n'"gated=$4"$'\n'"msg=${5//$'\n'/ }"$'\n'"region=$EFF_REGION"$'\n'"ruleset=$EFF_RS"$'\n'"wow=${S[wow]}"$'\n'"warn_market=$6"$'\n'"warn_companion=$7"
  [[ $out == "$STATUS_CACHE" ]] && return 0
  mkdir -p "$DIR"
  print -r -- "$out" > "$STATUSF.tmp" && mv -f "$STATUSF.tmp" "$STATUSF"
  STATUS_CACHE=$out
}

run_loop() {
  acquire_lock || return 0
  trap 'loop_cleanup' EXIT
  trap 'exit 0' TERM INT HUP

  local next=0 was=0 first=1 last_run=0 last_ok=0 prev_int='' last_err='' gated=0 state=starting msg=''
  local now t0 interval wowrun forced missing fv mk co onlyrun
  local started=$EPOCHSECONDS miss=0

  load_settings
  load_status
  [[ ${ST[last]} == <-> ]] && last_ok=${ST[last]}
  if fv=$(get_forever "${S[wow]}"); then
    EFF_REGION=$(eff_region "$fv"); EFF_RS=$(eff_ruleset "$fv")
    [[ -d $fv/Interface/AddOns/LifeOnAzeroth_Market ]] || log_msg 'Warning: the Market addon is not installed. Get it from CurseForge (Life on Azeroth: Market).'
  fi
  refresh_procs
  proc_running LifeOnAzerothCompanion && log_msg 'Warning: the Life on Azeroth Companion app is running. Only one program should write prices.'

  while true; do
    now=$EPOCHSECONDS
    [[ -e $SELF ]] || break
    # inside the app: stop when the app is gone (Platypus' own Quit), after a short start-up grace
    if [[ -n $APP ]] && (( now - started > 30 )); then
      if pgrep -f "${(b)APP}/Contents/MacOS/" >/dev/null 2>&1; then miss=0
      else (( miss++ >= 2 )) && break
      fi
    fi
    load_settings
    refresh_procs

    interval=$(cfg interval 60); [[ $interval == <-> ]] || interval=60
    if [[ -n $prev_int && $prev_int != $interval ]] && (( last_run > 0 )); then
      next=$(( last_run + interval * 60 + RANDOM % 181 ))
    fi
    prev_int=$interval

    if wow_running; then wowrun=1; else wowrun=0; fi
    (( wowrun && ! was )) && next=0
    was=$wowrun

    forced=0
    if [[ -e $CHECKNOW ]]; then rm -f "$CHECKNOW"; forced=1; next=0; fi

    if [[ ${S[paused]} == 1 ]] && (( ! forced )); then
      gated=0
    elif (( now >= next )); then
      onlyrun=$(cfg only_when_running 1)
      [[ $onlyrun == 1 ]] && onlyrun=1 || onlyrun=0
      missing=1
      fv=$(get_forever "${S[wow]}") && [[ -f $fv/Interface/AddOns/LifeOnAzeroth_Data/Data.lua ]] && missing=0
      if (( forced || first || ! onlyrun || wowrun || missing )); then
        first=0
        gated=0
        ensure_wow
        update_prices 0
        last_run=$EPOCHSECONDS
        case $KIND in
          installed)
            state=ok; last_ok=$last_run; msg=''; last_err=''
            log_msg "$RESULT"
            notify_ok "Prices updated: ${(U)EFF_REGION} ${SETS[$(( EFF_RS + 1 ))]}, from $WHEN. Type /reload in game."
            next=$(( last_run + interval * 60 + RANDOM % 181 )) ;;
          uptodate)
            state=ok; last_ok=$last_run; msg=''; last_err=''
            log_msg "$RESULT"
            next=$(( last_run + interval * 60 + RANDOM % 181 )) ;;
          info)
            state=ok; last_ok=$last_run; msg=$RESULT; last_err=''
            log_msg "$RESULT"
            next=$(( last_run + interval * 60 + RANDOM % 181 )) ;;
          offline)
            state=warn; msg='No connection'
            next=$(( last_run + 300 )) ;;
          *)
            state=warn; msg=$RESULT
            log_msg "Error: $RESULT"
            if [[ $RESULT != "$last_err" ]]; then last_err=$RESULT; notify_err "$RESULT"; fi
            next=$(( last_run + 600 + RANDOM % 601 )) ;;
        esac
      else
        gated=1
        next=$(( now + 60 ))
      fi
    fi

    mk=''; co=''
    fv=$(get_forever "${S[wow]}") && [[ ! -d $fv/Interface/AddOns/LifeOnAzeroth_Market ]] && mk=1
    proc_running LifeOnAzerothCompanion && co=1
    if [[ ${S[paused]} == 1 ]]; then
      write_status "$state" "$last_ok" 0 0 "$msg" "$mk" "$co"
    elif (( gated )); then
      write_status "$state" "$last_ok" 0 1 "$msg" "$mk" "$co"
    else
      write_status "$state" "$last_ok" "$next" 0 "$msg" "$mk" "$co"
    fi

    t0=$EPOCHSECONDS
    sleep 5 & wait $!
    if (( EPOCHSECONDS - t0 > 30 )) && (( next > EPOCHSECONDS + 15 )); then next=$(( EPOCHSECONDS + 15 )); fi
  done
  return 0
}

# ---------------------------------------------------------------- login item / update check / uninstall

write_agent() {
  local a
  local -a args
  mkdir -p "${AGENT:h}"
  if [[ -n $APP ]]; then args=(/usr/bin/open "$APP"); else args=(/bin/zsh "$SELF" --loop); fi
  {
    print -r -- '<?xml version="1.0" encoding="UTF-8"?>'
    print -r -- '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    print -r -- '<plist version="1.0"><dict>'
    print -r -- "<key>Label</key><string>$BUNDLE_ID</string>"
    print -r -- '<key>ProgramArguments</key><array>'
    for a in $args; do
      a=${a//&/&amp;}; a=${a//</&lt;}; a=${a//>/&gt;}
      print -r -- "<string>$a</string>"
    done
    print -r -- '</array>'
    print -r -- '<key>RunAtLoad</key><true/>'
    print -r -- '</dict></plist>'
  } > "$AGENT"
  plutil -lint "$AGENT" >/dev/null 2>&1
}

toggle_login() {
  if [[ -f $AGENT ]]; then
    launchctl bootout "gui/$UID/$BUNDLE_ID" >/dev/null 2>&1
    rm -f "$AGENT"
    return 0
  fi
  write_agent || { rm -f "$AGENT"; alert "Couldn't create the LaunchAgent."; return 1; }
  return 0
}

ver_gt() {
  local -a a b
  a=(${(s:.:)1}); b=(${(s:.:)2})
  local i n=$(( ${#a} > ${#b} ? ${#a} : ${#b} ))
  for (( i = 1; i <= n; i++ )); do
    (( ${a[i]:-0} > ${b[i]:-0} )) && return 0
    (( ${a[i]:-0} < ${b[i]:-0} )) && return 1
  done
  return 1
}

act_update_check() {
  local t remote line re='^[0-9]+(\.[0-9]+)*$' ans
  t=$(mktemp "${TMPDIR:-/tmp}/loa.XXXXXX") || return 1
  if ! fetch "$SOURCE" "$t"; then rm -f "$t"; alert "Couldn't reach the update source."; return 1; fi
  line=$(grep -m1 -iE '^[$]?version[[:space:]]*=' "$t")
  rm -f "$t"
  remote=$(print -r -- "$line" | sed -E "s/.*['\"]([0-9][0-9.]*)['\"].*/\1/")
  if ! [[ $remote =~ $re ]]; then alert "Couldn't read a version number from the update source."; return 1; fi
  if ver_gt "$remote" "$VERSION"; then
    ans=$(osascript -e 'on run argv' -e 'activate' \
      -e 'return button returned of (display dialog (item 1 of argv) with title (item 2 of argv) buttons {"Later", "Open page"} default button "Open page")' \
      -e 'end run' "Version $remote is available (you have $VERSION)." "$APPNAME" 2>/dev/null)
    [[ $ans == 'Open page' ]] && open "$SOURCE"
  else
    alert "You have the latest version ($VERSION)."
  fi
  return 0
}

trash_app() {
  osascript -e 'on run argv' -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' -e 'end run' "$APP" >/dev/null 2>&1 && return 0
  mv "$APP" "$HOME/.Trash/${${APP:t}%.app} $(strftime '%H%M%S' $EPOCHSECONDS).app" 2>/dev/null
}

do_uninstall() {
  stop_loop
  launchctl bootout "gui/$UID/$BUNDLE_ID" >/dev/null 2>&1
  rm -f "$AGENT" "$INI" "$STATUSF" "$STATUSF.tmp" "$CHECKNOW" "$NQUEUE" "$LOOP_PLIST" "$LOOP_PLIST.new" "$LOG"
  rmdir "$NTRIGGER" "$DIR" "$LOGDIR" >/dev/null 2>&1
  print -r -- 'Removed the Life on Azeroth price updater. The prices you have stay in the game.'
  [[ -n $APP && -d $APP ]] && trash_app
  return 0
}

act_uninstall() {
  osascript -e 'on run argv' -e 'activate' \
    -e 'display dialog (item 1 of argv) with title (item 2 of argv) buttons {"Cancel", "Uninstall"} default button "Cancel" cancel button "Cancel" with icon caution' \
    -e 'end run' 'Stop and remove the price updater? The prices already in the game stay. The app moves to the Trash.' "$APPNAME" >/dev/null 2>&1 || return 0
  do_uninstall
  print QUITAPP
}

# ---------------------------------------------------------------- menu actions

set_wow_folder() {
  local root
  root=$(norm_root "$1")
  if ! get_forever "$root" >/dev/null; then alert "That folder doesn't contain _forever_."; return 1; fi
  set_setting wow "$root"
  del_setting have
  touch_check
  return 0
}

act_folder() {
  load_settings; load_status
  local def=${S[wow]:-${ST[wow]:-/Applications/World of Warcraft}} root
  root=$(pick_folder "$def")
  [[ -n $root ]] && set_wow_folder "$root"
  return 0
}

handle_action() {
  local t=$1 i
  [[ $t == (●|○|☑|☐)\ * ]] && t=${t#* }
  if [[ $t == Uninstall* ]]; then act_uninstall; return 0; fi
  load_settings
  ensure_loop
  case $t in
    US|EU|KR|TW)             set_setting region "${(L)t}"; touch_check ;;
    'Auto-detect region')    del_setting region; touch_check ;;
    'PvP'|'Normal'|'Roleplay'|'Roleplay PvP')
      i=${SETS[(ie)$t]}; set_setting ruleset $(( i - 1 )); touch_check ;;
    'Auto-detect ruleset')   del_setting ruleset; touch_check ;;
    'Game folder:'*)  act_folder ;;
    'Check now')      touch_check ;;
    'Pause')          set_setting paused 1 ;;
    'Resume')         set_setting paused 0; touch_check ;;
    '30 minutes')     set_setting interval 30 ;;
    '1 hour')         set_setting interval 60 ;;
    '2 hours')        set_setting interval 120 ;;
    'Notify: all')          set_setting notify all ;;
    'Notify: errors only')  set_setting notify errors ;;
    'Notify: off')          set_setting notify off ;;
    'Only check while WoW is running')
      if [[ $(cfg only_when_running 1) == 1 ]]; then set_setting only_when_running 0; else set_setting only_when_running 1; fi ;;
    'Start at login')  toggle_login ;;
    'Open game folder')
      if [[ -d ${S[wow]} ]]; then open "${S[wow]}"; else alert 'The game folder is not set yet.'; fi ;;
    'Open log')
      mkdir -p "$LOGDIR"; [[ -f $LOG ]] || : > "$LOG"; open -t "$LOG" ;;
    'Check for script update') act_update_check ;;
  esac
  return 0
}

mk()  { [[ $1 == $2 ]] && print -rn -- '●' || print -rn -- '○'; }
chk() { [[ $1 == 1 ]] && print -rn -- '☑' || print -rn -- '☐'; }

show_menu() {
  load_settings; load_status
  ensure_loop
  local last=${ST[last]:-0} next=${ST[next]:-0} icon line rl rsl wl iv ivl nv nl onlyrun
  [[ $last == <-> ]] || last=0
  [[ $next == <-> ]] || next=0

  if [[ ${S[paused]} == 1 ]]; then
    icon='⏸'; line='Paused'
    (( last )) && line+=", last update $(strftime '%H:%M' $last)"
  else
    case ${ST[state]:-starting} in
      ok)   icon='✅' ;;
      warn) icon='⚠️' ;;
      *)    icon='⏳' ;;
    esac
    if (( last )); then line="Updated $(strftime '%H:%M' $last)"; else line='Not updated yet'; fi
    if [[ ${ST[gated]} == 1 ]]; then line+=', waiting for WoW'
    elif (( next )); then line+=", next check $(strftime '%H:%M' $next)"; fi
  fi
  print -r -- "DISABLED|$icon $line"
  [[ -n ${ST[msg]} ]] && print -r -- "DISABLED|↳ ${ST[msg]}"
  [[ ${ST[warn_market]} == 1 ]] && print -r -- 'DISABLED|⚠️ Market addon missing: get it from CurseForge (Life on Azeroth: Market)'
  [[ ${ST[warn_companion]} == 1 ]] && print -r -- 'DISABLED|⚠️ Companion app is running: only one program should write prices'
  print -r -- '----'

  if in_regions "${S[region]}"; then rl=${(U)S[region]}
  elif [[ -n ${ST[region]} ]]; then rl="${(U)ST[region]} (auto)"
  else rl='auto'; fi
  if [[ ${S[ruleset]} == [0-3] ]]; then rsl=${SETS[$(( S[ruleset] + 1 ))]}
  elif [[ ${ST[ruleset]} == [0-3] ]]; then rsl="${SETS[$(( ST[ruleset] + 1 ))]} (auto)"
  else rsl='auto'; fi
  wl=${S[wow]:-${ST[wow]}}
  [[ -n $wl ]] || wl='not set (click to choose)'
  local rsel=${S[region]} rssel=${S[ruleset]}
  in_regions "$rsel" || rsel=auto
  [[ $rssel == [0-3] ]] || rssel=auto
  print -r -- "SUBMENU|Region: $rl|$(mk $rsel auto) Auto-detect region|$(mk $rsel us) US|$(mk $rsel eu) EU|$(mk $rsel kr) KR|$(mk $rsel tw) TW"
  print -r -- "SUBMENU|Ruleset: $rsl|$(mk $rssel auto) Auto-detect ruleset|$(mk $rssel 0) PvP|$(mk $rssel 1) Normal|$(mk $rssel 2) Roleplay|$(mk $rssel 3) Roleplay PvP"
  print -r -- "Game folder: $wl"
  print -r -- '----'

  print -r -- 'Check now'
  if [[ ${S[paused]} == 1 ]]; then print -r -- 'Resume'; else print -r -- 'Pause'; fi

  iv=${S[interval]:-60}
  [[ $iv == (30|60|120) ]] || iv=60
  case $iv in 30) ivl='30 minutes' ;; 120) ivl='2 hours' ;; *) ivl='1 hour' ;; esac
  print -r -- "SUBMENU|Check interval: $ivl|$(mk $iv 30) 30 minutes|$(mk $iv 60) 1 hour|$(mk $iv 120) 2 hours"

  nv=${S[notify]:-all}
  [[ $nv == (all|errors|off) ]] || nv=all
  case $nv in errors) nl='errors only' ;; off) nl='off' ;; *) nl='all' ;; esac
  print -r -- "SUBMENU|Notifications: $nl|$(mk $nv all) Notify: all|$(mk $nv errors) Notify: errors only|$(mk $nv off) Notify: off"

  onlyrun=${S[only_when_running]:-1}
  print -r -- "$(chk $onlyrun) Only check while WoW is running"
  if [[ -f $AGENT ]]; then print -r -- "$(chk 1) Start at login"; else print -r -- "$(chk 0) Start at login"; fi
  print -r -- '----'

  print -r -- 'Open game folder'
  print -r -- 'Open log'
  print -r -- '----'
  print -r -- 'Check for script update'
  print -r -- 'Uninstall…'
}

# ---------------------------------------------------------------- main

usage() {
  print -r -- 'Usage: LifeOnAzerothPrices.sh [--once] [--loop] [--uninstall] [--wow <path>] [--region <us|eu|kr|tw>] [--ruleset <name|0-3>]'
}

main() {
  local do_once=0 do_loop=0 do_unin=0 cli=0 opt_wow='' opt_region='' opt_ruleset='' i
  local -a pos
  pos=()
  while (( $# )); do
    case $1 in
      --once)      do_once=1 ;;
      --loop)      do_loop=1 ;;
      --start)     ensure_loop; return 0 ;;
      --uninstall) do_unin=1 ;;
      --wow|--region|--ruleset)
        if (( $# < 2 )); then print -u2 -r -- "Missing value for $1"; return 2; fi
        case $1 in
          --wow) opt_wow=$2; cli=1 ;;
          --region) opt_region=$2; cli=1 ;;
          --ruleset) opt_ruleset=$2; cli=1 ;;
        esac
        shift ;;
      -h|--help)   usage; return 0 ;;
      -psn_*)      ;;
      *)           pos+=("$1") ;;
    esac
    shift
  done

  if (( do_unin )); then do_uninstall; return 0; fi
  if (( do_loop )); then run_loop; return 0; fi

  if [[ -n $opt_wow ]]; then
    load_settings
    local root; root=$(norm_root "$opt_wow")
    if ! get_forever "$root" >/dev/null; then
      print -u2 -r -- "Can't find World of Warcraft: Forever in '$opt_wow'."
      return 1
    fi
    set_setting wow "$root"
  fi
  if [[ -n $opt_region ]]; then
    opt_region=${(L)opt_region}
    if ! in_regions "$opt_region"; then print -u2 -r -- 'Region must be us, eu, kr or tw.'; return 2; fi
    set_setting region "$opt_region"
  fi
  if [[ -n $opt_ruleset ]]; then
    local rsok=0 want_rs=${(L)opt_ruleset} cand
    if [[ $opt_ruleset == [0-3] ]]; then
      set_setting ruleset "$opt_ruleset"; rsok=1
    else
      for (( i = 1; i <= ${#SETS}; i++ )); do
        cand=${SETS[i]}
        if [[ ${(L)cand} == "$want_rs" ]]; then set_setting ruleset $(( i - 1 )); rsok=1; break; fi
      done
    fi
    if (( ! rsok )); then print -u2 -r -- 'Ruleset must be PvP, Normal, Roleplay, Roleplay PvP or 0-3.'; return 2; fi
  fi

  if (( do_once || cli )); then
    load_settings
    if ! get_forever "${S[wow]}" >/dev/null; then
      local found; found=$(find_wow)
      [[ -n $found ]] && { set_setting wow "$found"; load_settings; }
    fi
    refresh_procs
    local fv0; fv0=$(get_forever "${S[wow]}")
    [[ -n $fv0 && ! -d $fv0/Interface/AddOns/LifeOnAzeroth_Market ]] && print -u2 -r -- 'The Market addon is not installed yet. Get it from CurseForge (Life on Azeroth: Market).'
    proc_running LifeOnAzerothCompanion && print -u2 -r -- 'The Life on Azeroth Companion app is running too. Only one program should write prices.'
    update_prices 1
    local rc=$?
    print -r -- "$RESULT"
    return $rc
  fi

  drain_notifications
  if (( ${#pos} )); then
    local a
    for a in "${pos[@]}"; do
      if [[ ${${a%%/#}:t} == notify-trigger ]]; then ensure_loop; else handle_action "$a"; fi
    done
    return 0
  fi

  show_menu
}

main "$@"
