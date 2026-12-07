#!/bin/bash
# Installer / uninstaller for the mullvad-netns backend. Run as root.
#
#   sudo ./install.sh --lan 192.0.2.0/24 --lan-dns 192.0.2.53 --user alice
#   sudo ./install.sh                     # re-run: only changed files are replaced
#   sudo ./install.sh --uninstall         # restore everything from the backups
#
# Options: --lan CIDR --lan-dns IP --user NAME   (needed only to create /etc/mullvad-netns.conf)
#          --restart       restart mullvad-netns.service (drops Chrome's tunnel briefly)
#          --sudoers       if the user cannot run the new commands without a password,
#                          write /etc/sudoers.d/mullvad-netns-v2 (visudo-checked); without
#                          this flag the installer only reports and explains
#          --skip-refresh  do not download the relay list now
#          --dry-run       print what would happen, change nothing
#          --uninstall     undo every recorded install, newest first
#
# Every replaced file is copied to /var/lib/mullvad-netns/backup/<timestamp>/
# with a MANIFEST, including the v1 state files the new backend later rewrites
# (mullvad.active, servers), so --uninstall returns v1 to exactly its prior
# files. mullvad-netns.service is replaced (backed up; never restarted unless
# --restart). Never touched: other sudoers files, chrome-mullvad,
# chrome-vpn-indicator, the Spotify/dev relay units.
unset SHELLOPTS BASHOPTS BASH_ENV ENV CDPATH GLOBIGNORE 2>/dev/null || true
set +x
export -n SHELLOPTS BASHOPTS 2>/dev/null || true
set -euo pipefail
umask 022
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SRC=$(dirname "$(readlink -f "$0")")
LIB=/var/lib/mullvad-netns
BACKUPS=${LIB}/backup
SITE_CONF=/etc/mullvad-netns.conf
SUDOERS=/etc/sudoers.d/mullvad-netns-v2
DEVICE=/etc/wireguard/mullvad-device.conf
BIN=/usr/local/sbin/mullvad-netns
TIMER=mullvad-netns-relays.timer

LAN="" LAN_DNS="" USER_NAME="" WRITE_SUDOERS=0 RESTART=0 SKIP_REFRESH=0 DRY=0 UNINSTALL=0
BDIR=""
tmp=""

say() { printf 'install: %s\n' "$*"; }
die() { printf 'install: error: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

while (($#)); do
  case $1 in
    --lan) [[ $# -ge 2 ]] || usage; LAN=$2; shift 2 ;;
    --lan-dns) [[ $# -ge 2 ]] || usage; LAN_DNS=$2; shift 2 ;;
    --user) [[ $# -ge 2 ]] || usage; USER_NAME=$2; shift 2 ;;
    --restart) RESTART=1; shift ;;
    --sudoers) WRITE_SUDOERS=1; shift ;;
    --skip-refresh) SKIP_REFRESH=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help) usage ;;
    *) usage ;;
  esac
done

[[ ${EUID} -eq 0 ]] || die "run as root (sudo ./install.sh)"
[[ -z $LAN || $LAN =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || die "invalid --lan"
[[ -z $LAN_DNS || $LAN_DNS =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "invalid --lan-dns"
[[ -z $USER_NAME || $USER_NAME =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "invalid --user"

have_systemd() { [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null; }

# Run a mutating command, or just print it with --dry-run.
act() {
  if ((DRY)); then
    say "would run: $*"
  else
    "$@"
  fi
}

# ---- backup bookkeeping ------------------------------------------------------

start_backup() {
  [[ -n $BDIR ]] && return 0
  local base stamp n=0
  stamp=$(date +%Y%m%d-%H%M%S)
  base=${BACKUPS}/${stamp}
  while [[ -e $base ]]; do n=$((n + 1)); base=${BACKUPS}/${stamp}-${n}; done
  BDIR=$base
  mkdir -p "${BDIR}/files"
  chmod 700 "$BACKUPS" "$BDIR"
  : >"${BDIR}/MANIFEST"
  say "backup directory ${BDIR}"
}

record() { printf '%s\t%s\n' "$1" "$2" >>"${BDIR}/MANIFEST"; }

backup_existing() {
  local dest=$1
  mkdir -p "${BDIR}/files$(dirname "$dest")"
  cp -a --no-dereference "$dest" "${BDIR}/files${dest}"
  record replaced "$dest"
}

ensure_dir() {
  local dir=$1
  [[ -d $dir ]] && return 0
  if ((DRY)); then say "would create directory ${dir}"; return 0; fi
  start_backup
  local parent
  parent=$(dirname "$dir")
  [[ -d $parent ]] || ensure_dir "$parent"
  mkdir -m 755 "$dir"
  record createddir "$dir"
}

# place SRC DEST MODE : copy only when different, backing up what it replaces.
place() {
  local src=$1 dest=$2 mode=$3 current
  if [[ -f $dest && ! -L $dest ]]; then
    current=$(stat -c '%a %u:%g' -- "$dest")
    if cmp -s -- "$src" "$dest" && [[ $current == "$mode 0:0" ]]; then
      say "unchanged ${dest}"
      return 0
    fi
  fi
  if ((DRY)); then
    say "would install ${dest} (mode ${mode})$([[ -e $dest || -L $dest ]] && echo ', backing up the old file')"
    return 0
  fi
  ensure_dir "$(dirname "$dest")"
  start_backup
  if [[ -e $dest || -L $dest ]]; then
    backup_existing "$dest"
  else
    record created "$dest"
  fi
  install -m "$mode" -o root -g root -- "$src" "${dest}.new.$$"
  mv -f -- "${dest}.new.$$" "$dest"
  say "installed ${dest}"
}

# ---- uninstall ---------------------------------------------------------------

do_uninstall() {
  local m dir kind path restored=0
  local -a manifests=()
  if [[ -d $BACKUPS ]]; then
    mapfile -t manifests < <(find "$BACKUPS" -mindepth 2 -maxdepth 2 -name MANIFEST | sort -r)
  fi
  if ((${#manifests[@]} == 0)); then
    say "no unrestored backup manifest under ${BACKUPS}; nothing to do"
    return 0
  fi
  if have_systemd; then
    # Only timers whose unit file this install created: a pre-existing timer
    # was not enabled by us and stays as it was. Done before the unit files go.
    local t
    for t in "$TIMER" mullvad-netns-status.timer; do
      if grep -qsxF -- "$(printf 'created\t/etc/systemd/system/%s' "$t")" "${manifests[@]}"; then
        act systemctl disable --now "$t" || true
      fi
    done
  fi
  for m in "${manifests[@]}"; do
    dir=$(dirname "$m")
    say "restoring manifest ${dir}"
    # Newest line first, so created directories go after the files in them.
    while IFS=$'\t' read -r kind path; do
      [[ $path == /* && $path != *..* ]] || { say "skipping odd manifest path"; continue; }
      case $kind in
        replaced)
          if ((DRY)); then say "would restore ${path}"; continue; fi
          rm -f -- "${path}.restore.$$"
          cp -a --no-dereference "${dir}/files${path}" "${path}.restore.$$"
          mv -f -- "${path}.restore.$$" "$path"
          say "restored ${path}"
          ;;
        created)
          if ((DRY)); then say "would remove ${path}"; continue; fi
          rm -f -- "$path"
          say "removed ${path}"
          ;;
        createddir)
          if ((DRY)); then say "would remove directory ${path} if empty"; continue; fi
          rmdir -- "$path" 2>/dev/null || true
          ;;
      esac
    done < <(tac "$m")
    if ((!DRY)); then mv -- "$m" "${dir}/MANIFEST.restored"; fi
    restored=$((restored + 1))
  done
  if have_systemd; then act systemctl daemon-reload || true; fi
  say "uninstalled (${restored} manifest(s) restored)"
}

# ---- install -----------------------------------------------------------------

# Does USER have a NOPASSWD rule that covers `mullvad-netns ARGS`? sudo itself
# decides whether the invocation is permitted (sudo -l -U USER CMD checks that
# exact command line); it does not print the NOPASSWD tag for it, so that is
# read from the rule listing. This is an approximation of sudoers matching:
# bash globs stand in for sudoers wildcards, and commands are split on commas.
# Like sudo, the last matching rule wins, so a later PASSWD: entry (same line
# or a later rule/file) for the same command overrides an earlier NOPASSWD:.
invocation_nopasswd() {
  local user=$1 inv="$BIN $2" line rest pat tag verdict=1
  local -a argv pats
  read -ra argv <<<"$2"
  sudo -l -U "$user" "$BIN" "${argv[@]}" >/dev/null 2>&1 || return 1
  while IFS= read -r line; do
    [[ $line =~ ^[[:space:]]*\( ]] || continue
    rest=${line#*) }
    tag=PASSWD
    IFS=',' read -ra pats <<<"$rest"
    for pat in "${pats[@]}"; do
      pat=${pat#"${pat%%[![:space:]]*}"}
      while [[ $pat =~ ^([A-Z_]+):[[:space:]]* ]]; do
        case ${BASH_REMATCH[1]} in
          NOPASSWD | PASSWD) tag=${BASH_REMATCH[1]} ;;
        esac
        pat=${pat#"${BASH_REMATCH[0]}"}
      done
      pat=${pat%"${pat##*[![:space:]]}"}
      [[ -n $pat ]] || continue
      # shellcheck disable=SC2053
      if [[ $pat == ALL || $pat == "$BIN" || $inv == $pat ]]; then
        if [[ $tag == NOPASSWD ]]; then verdict=0; else verdict=1; fi
      fi
    done
  done < <(sudo -l -U "$user" 2>/dev/null)
  return "$verdict"
}

sudoers_step() {
  local inv rules
  local -a missing=()
  if [[ -z $USER_NAME ]]; then
    say "no user known; skipping sudoers (pass --user)"
    return 0
  fi
  if ! command -v sudo >/dev/null; then
    say "sudo not found; skipping sudoers"
    return 0
  fi
  for inv in "set dns adguard" "relays-refresh" "multihop a b"; do
    invocation_nopasswd "$USER_NAME" "$inv" || missing+=("$inv")
  done
  if ((${#missing[@]} == 0)); then
    say "sudoers: ${USER_NAME} can already run the new commands without a password; leaving sudoers alone"
    return 0
  fi
  say "sudoers: ${USER_NAME} cannot run these without a password: ${missing[*]}"
  rules=$(sudo -l -U "$USER_NAME" 2>/dev/null | grep -F "$BIN" || true)
  if [[ -n $rules ]]; then
    say "sudoers: existing rules that mention ${BIN}:"
    while IFS= read -r inv; do say "  ${inv}"; done <<<"$rules"
  else
    say "sudoers: no existing rule mentions ${BIN}"
  fi
  if ((!WRITE_SUDOERS)); then
    say "sudoers: not changing anything. Either allow the binary with any arguments:"
    say "  ${USER_NAME} ALL=(root) NOPASSWD: ${BIN}"
    say "  or re-run this installer with --sudoers to write ${SUDOERS}"
    return 0
  fi
  command -v visudo >/dev/null || { say "visudo not found; not writing sudoers"; return 0; }
  sed "s|@USER@|${USER_NAME}|" "${SRC}/sudoers.example" >"${tmp}/sudoers"
  visudo -cf "${tmp}/sudoers" >/dev/null || die "generated sudoers failed visudo -cf; nothing written"
  place "${tmp}/sudoers" "$SUDOERS" 440
  say "sudoers: wrote ${SUDOERS} (rules in /etc/sudoers.d are read in order; a later PASSWD rule for the same command would still win)"
}

# Back up the v1 files the new backend rewrites later, and record the files it
# creates, so --uninstall returns v1 to exactly its prior state. Only on the
# first install (no unrestored manifest): later runs add nothing.
record_runtime_files() {
  local f
  start_backup
  for f in /etc/wireguard/mullvad.active "${LIB}/servers"; do
    if [[ -e $f || -L $f ]]; then backup_existing "$f"; else record created "$f"; fi
  done
  for f in "$DEVICE" "${LIB}/relays.json" "${LIB}/relays.tsv" "${LIB}/settings" "${LIB}/state"; do
    if [[ ! -e $f ]]; then record created "$f"; fi
  done
}

# Print what replacing an existing, different unit file changes (local edits
# would be lost); the old file is backed up by place.
show_unit_diff() {
  local new=$1 old=$2
  [[ -f $old && ! -L $old ]] || return 0
  cmp -s -- "$new" "$old" && return 0
  say "${old} differs from the packaged unit and will be replaced (the old file is backed up). Changes:"
  { diff -u -- "$old" "$new" || true; } | sed 's/^/    /'
}

do_install() {
  local f existing_user first=1 new_conf=0
  [[ -d $BACKUPS ]] && [[ -n $(find "$BACKUPS" -mindepth 2 -maxdepth 2 -name MANIFEST -print -quit) ]] && first=0
  for f in mullvad-netns mullvad-netns-relays.py mullvad-netns-relays.service \
           mullvad-netns-relays.timer mullvad-netns.service mullvad-netns-status.service \
           mullvad-netns-status.timer mullvad-netns-failed.service mullvad-netns.conf.example sudoers.example; do
    [[ -f ${SRC}/${f} ]] || die "missing ${SRC}/${f}"
  done
  bash -n "${SRC}/mullvad-netns" || die "mullvad-netns has a syntax error"
  if ! python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "${SRC}/mullvad-netns-relays.py"; then
    die "relay helper does not parse"
  fi
  tmp=$(mktemp -d)
  trap 'rm -rf "${tmp:-}"' EXIT

  # Site configuration: only created when absent.
  if [[ ! -e $SITE_CONF ]]; then
    [[ -n $LAN && -n $LAN_DNS && -n $USER_NAME ]] \
      || die "${SITE_CONF} does not exist: pass --lan, --lan-dns and --user to create it"
    sed -e "s|^LAN=.*|LAN=${LAN}|" -e "s|^LAN_DNS=.*|LAN_DNS=${LAN_DNS}|" \
        -e "s|^NOTIFY_USER=.*|NOTIFY_USER=${USER_NAME}|" "${SRC}/mullvad-netns.conf.example" >"${tmp}/conf"
    new_conf=1
  else
    say "keeping existing ${SITE_CONF}"
    if [[ -z $USER_NAME ]]; then
      existing_user=$(sed -n 's/^NOTIFY_USER=\([a-z_][a-z0-9_-]*\)$/\1/p' "$SITE_CONF" | head -n1)
      USER_NAME=$existing_user
    fi
  fi

  # Before anything is replaced: the running status timer would otherwise start
  # creating state files as soon as the new script is in place.
  if ((first && !DRY)); then record_runtime_files; fi
  if ((new_conf)); then place "${tmp}/conf" "$SITE_CONF" 644; fi

  # The helper first: the new script, once in place, calls it on its next tick.
  place "${SRC}/mullvad-netns-relays.py" /usr/local/libexec/mullvad-netns-relays.py 755
  place "${SRC}/mullvad-netns" "$BIN" 755
  place "${SRC}/mullvad-netns-relays.service" /etc/systemd/system/mullvad-netns-relays.service 644
  place "${SRC}/mullvad-netns-relays.timer" /etc/systemd/system/mullvad-netns-relays.timer 644
  show_unit_diff "${SRC}/mullvad-netns-status.service" /etc/systemd/system/mullvad-netns-status.service
  place "${SRC}/mullvad-netns-status.service" /etc/systemd/system/mullvad-netns-status.service 644
  show_unit_diff "${SRC}/mullvad-netns-status.timer" /etc/systemd/system/mullvad-netns-status.timer
  place "${SRC}/mullvad-netns-status.timer" /etc/systemd/system/mullvad-netns-status.timer 644
  show_unit_diff "${SRC}/mullvad-netns-failed.service" /etc/systemd/system/mullvad-netns-failed.service
  place "${SRC}/mullvad-netns-failed.service" /etc/systemd/system/mullvad-netns-failed.service 644

  # The boot unit now starts when either the device key or the legacy conf exists.
  show_unit_diff "${SRC}/mullvad-netns.service" /etc/systemd/system/mullvad-netns.service
  place "${SRC}/mullvad-netns.service" /etc/systemd/system/mullvad-netns.service 644

  sudoers_step

  if have_systemd; then
    act systemctl daemon-reload
    act systemctl enable --now "$TIMER"
    act systemctl enable --now mullvad-netns-status.timer
  else
    say "systemd not running; skipping daemon-reload and timer"
  fi

  if ((DRY)); then
    say "would import the device key if needed and refresh the relay list"
    return 0
  fi

  local had_device=0
  [[ -e $DEVICE ]] && had_device=1
  if ((!had_device)); then
    if [[ -e /etc/wireguard/mullvad.conf ]]; then
      if ! "$BIN" import-key /etc/wireguard/mullvad.conf; then
        say "warning: import-key failed; run it by hand"
      fi
    else
      say "no /etc/wireguard/mullvad.conf to import a key from; run: mullvad-netns import-key <conf>"
    fi
  fi
  if ((SKIP_REFRESH)); then
    say "skipping relay refresh"
  elif ! "$BIN" relays-refresh; then
    say "warning: relay refresh failed (the timer retries daily)"
  fi
  if ((RESTART)); then
    if have_systemd; then
      systemctl restart mullvad-netns.service
    else
      "$BIN" up
    fi
  else
    say "not restarting anything; the running tunnel is untouched"
  fi
  say "done"
}

if ((UNINSTALL)); then
  do_uninstall
else
  if ((!DRY)); then mkdir -p "$LIB"; fi
  do_install
fi
