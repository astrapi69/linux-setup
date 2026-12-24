#!/usr/bin/env bash
# check-ssh-key-login.sh - can this user log in over SSH with a key on this
# machine? It changes nothing.
#
# Usage: check-ssh-key-login.sh [USER]
#
# Without USER it checks the invoking user: SUDO_USER when it names an
# account here other than root (the rule provision-security.sh applies to
# SUDO_USER), else the caller.
#
# It prints one line on standard output and nothing else:
#   yes: <why>            exit 0, key login is possible
#   no: <why>             exit 1, it is not
#   cannot tell: <why>    exit 1, this check cannot tell
# A usage error prints the usage on standard error and exits 2. Diagnostics,
# such as sshd's own messages, go to standard error. Every character of the
# line outside printable ASCII, a control character from a file name or the
# configuration among them, is printed as "?".
#
# harden asks it before it touches SSH and applies the SSH baseline only on
# yes: the baseline switches password login and root login off. The check
# does not reproduce sshd. It says yes only in the plain case described
# here; what it does not evaluate makes the answer "cannot tell". "no" says
# that the check found no way in for the user: no account, uid 0, no home,
# a shell that refuses, PubkeyAuthentication no, a list that leaves the
# user out, or no key that counts in the files it reads. sshd may still let
# a key in where the check says no (a missing home with an absolute
# AuthorizedKeysFile, a user without a shell who only forwards ports); for
# harden that is the same as "cannot tell", since it leaves SSH as it is on
# both. The rules follow OpenSSH 10.2p1 (sshd(8), sshd_config(5) and the
# sources auth.c allowed_user and expand_authorized_keys, auth2-pubkey.c,
# auth2-pubkeyfile.c, auth-options.c, authfile.c, misc.c safe_path and
# skip_space, servconf.c match_cfg_line):
#
# - The account exists, is not root (uid 0: the baseline sets
#   PermitRootLogin no) and has a home directory and a login shell that
#   sshd accepts: a regular file with an execute bit, /bin/sh when the
#   field is empty. nologin and false count as no shell.
# - sshd is installed and sshd -T -C user=USER -f SSHD_CONFIG prints the
#   configuration that applies to USER (it needs root), read from the file
#   this check reads itself.
# - In that configuration: RefuseConnection yes is "no", PubkeyAuthentication
#   no is "no". "cannot tell" are: AuthenticationMethods that is not any and
#   has no list that is publickey alone; ForceCommand or ChrootDirectory set;
#   RevokedKeys set (sshd refuses every key when it cannot read that file);
#   UsePAM not yes (without PAM sshd refuses a locked account, which this
#   check does not look at); PermitTTY no (a login without a terminal does
#   not count); PubkeyAcceptedAlgorithms that is not a plain list of names
#   (it starts with +, - or ^, or holds *, ? or !), which the check would
#   have to expand against sshd's own lists.
# - sshd_config (LS_SSHD_CONFIG, default /etc/ssh/sshd_config) and the files
#   its Include lines name (a relative name below the directory of
#   sshd_config, glob patterns expanded, up to 16 levels deep) hold Match
#   lines only on User, Group or All. sshd -T -C user= leaves out every
#   block on Address, LocalAddress, LocalPort, Host or RDomain (servconf.c
#   match_cfg_line), so any other criterion is "cannot tell", and so are a
#   Match, Include or AuthorizedKeysFile line with a quote (in the keyword
#   too) or a backslash, an Include starting with ~, nesting deeper than 16
#   levels and a configuration file this check cannot read.
# - The service: options on sshd's command line apply on top of sshd_config,
#   and sshd -T above does not see them (sshd(8), -f and -o). So a yes needs
#   ssh.service, else sshd.service, as systemd runs it (systemctl show,
#   drop-ins and overrides included) to start sshd with no option but -D and
#   $SSHD_OPTS, and SSHD_OPTS to be empty in the unit's Environment= and in
#   its EnvironmentFile= files; anything else, and a machine where systemd
#   has neither unit loaded, is "cannot tell".
# - DenyUsers, AllowUsers, DenyGroups, AllowGroups: plain names are
#   evaluated; a pattern (* ? !), a list (,) or a USER@HOST form is not,
#   and makes the answer "cannot tell" unless a plain name already refuses.
# - The key files are the AuthorizedKeysFile entries with the tokens %%, %h,
#   %u and %U replaced, a relative path below the home. An entry with a
#   wildcard or another token is not read; like AuthorizedKeysCommand and
#   TrustedUserCAKeys it makes the answer "cannot tell" when no other file
#   holds a usable key.
# - Everything about a key file runs with the user's ids, as sshd reads it
#   (temporarily_use_uid): when this check runs as root, setpriv switches to
#   the user's uid, gid and groups first. So the check learns about the
#   user's paths only what the user can find out, and a file only root can
#   read is no key file to it. For each file, in sshd's order: it must
#   exist, be a regular file and be readable (a missing file and one the
#   user cannot read give the same answer); with StrictModes yes the file
#   and each directory above it up to the home (or up to /) are owned by
#   the user or root and not writable by group or others; then at most
#   262144 bytes and 2000 lines are read, and a larger file is "cannot
#   tell". All of it runs under timeout, LS_SSH_KEY_FILES_TIME_LIMIT seconds
#   (default 20); when the limit strikes the answer is "cannot tell".
# - A key counts only from a file on storage that is there at the next
#   login as it is now (storage_problem below): sshd reads the key file
#   before the login's session starts, so a home that is unlocked or
#   mounted at login (eCryptfs, fscrypt, systemd-homed, pam_mount) or a
#   network file system makes the answer "cannot tell" unless another file
#   holds a key that counts.
# - A line counts when it reads "TYPE KEY" or "OPTIONS TYPE KEY", each
#   followed by an optional comment, after spaces and tabs only (sshd skips
#   no other blank, misc.c skip_space), with OPTIONS cut as sshd cuts them
#   (up to the first space or tab outside double quotes) and not ending in
#   a comma (sshd refuses such a line), and:
#   - TYPE is one of ssh-ed25519, ssh-rsa, ecdsa-sha2-nistp256,
#     ecdsa-sha2-nistp384, ecdsa-sha2-nistp521, sk-ssh-ed25519@openssh.com
#     and sk-ecdsa-sha2-nistp256@openssh.com (a certificate never counts),
#     and KEY is a base64 field that ssh-keygen -l reads as a key of TYPE;
#   - OPTIONS holds only no-agent-forwarding, no-port-forwarding,
#     no-X11-forwarding, no-user-rc (they switch off what a login does not
#     need), agent-forwarding, port-forwarding, X11-forwarding, user-rc,
#     pty (they switch on what is on by default) and no-touch-required (it
#     drops a check). Any other option, no-pty among them, and any option
#     with a value make the line not count;
#   - PubkeyAcceptedAlgorithms accepts TYPE (an RSA key signs with
#     rsa-sha2-512, rsa-sha2-256 or ssh-rsa);
#   - an RSA key has at least RequiredRSASize bits (1024 where sshd does
#     not report it);
#   - a security key (TYPE sk-...) counts only while PubkeyAuthOptions is
#     none;
#   - no earlier line, in this file or an earlier one, holds the same key
#     (by its fingerprint) without counting: sshd uses the first line that
#     holds the key, so a line with command= or from= before it decides
#     what the login gets, and the answer is "cannot tell" unless another
#     key counts.
#
# Not checked, because they refuse password login as well, so that the
# baseline takes no access away: account and password expiry and PAM
# account rules. Outside what the check can see: the client's side (whether
# the user holds the private key and offers it), the drop-in's own
# MaxAuthTries and algorithm lists, and every other account.

set -euo pipefail
export LC_ALL=C

PROG="${0##*/}"
SSHD_CONFIG="${LS_SSHD_CONFIG:-/etc/ssh/sshd_config}"
SSHD_DIR="$(dirname -- "$SSHD_CONFIG")"
MAX_KEY_FILE_BYTES=262144
MAX_KEY_FILE_LINES=2000
KEY_FILES_TIME_LIMIT="${LS_SSH_KEY_FILES_TIME_LIMIT:-20}"
if [[ ! "$KEY_FILES_TIME_LIMIT" =~ ^[1-9][0-9]{0,3}$ ]]; then
  KEY_FILES_TIME_LIMIT=20
fi

usage() {
  printf 'Usage: %s [USER]\n' "$PROG" >&2
  printf 'Prints one line, yes, no or cannot tell and why; exit 0 for yes, 1 otherwise, 2 for a usage error.\n' >&2
  exit 2
}

# answer <yes|no|cannot tell> <why> - the one line, then the exit code.
answer() {
  local why="$2"
  why="${why//[![:print:]]/?}"
  printf '%s: %s\n' "$1" "$why"
  if [[ "$1" == "yes" ]]; then
    exit 0
  fi
  exit 1
}

# A user name as passwd holds it: no whitespace, ":", "/" or ",", which
# would break the passwd entry, the -C argument of sshd or this line.
is_user_name() {
  [[ "$1" =~ ^[A-Za-z0-9._][A-Za-z0-9._@-]*[$]?$ ]]
}

# --- which user
if (($# > 1)); then
  usage
fi
if (($# == 1)); then
  [[ -n "$1" && "$1" != -* ]] || usage
  is_user_name "$1" || usage
  user="$1"
else
  user=""
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]] \
    && sudo_pw="$(getent passwd -- "$SUDO_USER")"; then
    IFS=: read -r pw_name _ pw_uid pw_gid _ pw_home _ <<<"$sudo_pw"
    if [[ "$pw_name" == "$SUDO_USER" && "$pw_uid" =~ ^[0-9]+$ && "$pw_uid" != 0 \
      && "$pw_gid" =~ ^[0-9]+$ && "$pw_home" == /* ]]; then
      user="$pw_name"
    fi
  fi
  if [[ -z "$user" ]]; then
    user="$(id -un 2>/dev/null)" || answer "cannot tell" "the calling user has no name"
  fi
  is_user_name "$user" || answer "cannot tell" "the name of the invoking user is not a plain user name"
fi

# --- the account
# getent also answers a number with the account of that uid; only the
# entry of exactly this name counts.
entry="$(getent passwd -- "$user")" || answer "no" "there is no account named $user"
IFS=: read -r name _ uid gid _ home shell <<<"$entry"
[[ "$name" == "$user" ]] || answer "no" "there is no account named $user"
[[ "$uid" =~ ^[0-9]+$ && "$gid" =~ ^[0-9]+$ ]] \
  || answer "cannot tell" "the account $user has no numeric uid and gid"
if [[ "$uid" == 0 ]]; then
  answer "no" "$user has uid 0, and the SSH baseline switches root login off (PermitRootLogin no)"
fi
[[ "$home" == /* && -d "$home" ]] || answer "no" "the home $home of $user is not a directory"

login_shell="${shell:-/bin/sh}"
if [[ ! -f "$login_shell" ]]; then
  answer "no" "the login shell $login_shell of $user is not a file"
fi
shell_mode="$(stat -L -c '%a' -- "$login_shell")"
if (((8#$shell_mode & 8#111) == 0)); then
  answer "no" "the login shell $login_shell of $user is not executable"
fi
case "${login_shell##*/}" in
  nologin | false)
    answer "no" "the login shell of $user is $login_shell, which refuses a login"
    ;;
esac

# --- the configuration sshd applies to this user
command -v sshd >/dev/null 2>&1 || answer "no" "no SSH server is installed here (sshd not found)"
# -f: the file the Match and Include scan below reads, not only the one
# sshd was built with.
effective="$(sshd -T -C "user=$user" -f "$SSHD_CONFIG")" \
  || answer "cannot tell" "sshd -T -C user=$user failed (it needs root and a valid configuration)"
[[ -n "$effective" ]] || answer "cannot tell" "sshd -T -C user=$user printed nothing"

# The first value of keyword $1, everything after the keyword.
first() {
  awk -v k="$1" '$1 == k { sub(/^[^ ]+ /, ""); print; exit }' <<<"$effective"
}

# Every value of keyword $1, one per line (sshd -T prints one line per
# entry of AllowUsers, DenyUsers, AllowGroups and DenyGroups).
values() {
  awk -v k="$1" '$1 == k { sub(/^[^ ]+ /, ""); print }' <<<"$effective"
}

for keyword in pubkeyauthentication authenticationmethods authorizedkeysfile \
  authorizedkeyscommand trustedusercakeys strictmodes pubkeyacceptedalgorithms \
  forcecommand chrootdirectory revokedkeys pubkeyauthoptions permittty; do
  [[ -n "$(first "$keyword")" ]] \
    || answer "cannot tell" "sshd -T -C user=$user did not report $keyword"
done

# RefuseConnection (OpenSSH 10.0 and later) ends every connection.
if [[ "$(first refuseconnection)" == "yes" ]]; then
  answer "no" "RefuseConnection is yes for $user: sshd ends every connection"
fi

pubkey="$(first pubkeyauthentication)"
[[ "$pubkey" == "yes" ]] || answer "no" "PubkeyAuthentication is $pubkey for $user"

auth_methods="$(first authenticationmethods)"
if [[ "$auth_methods" != "any" ]]; then
  read -ra method_lists <<<"$auth_methods"
  key_alone=0
  for method_list in "${method_lists[@]}"; do
    if [[ "$method_list" == "publickey" ]]; then
      key_alone=1
    fi
  done
  ((key_alone)) \
    || answer "cannot tell" "AuthenticationMethods $auth_methods asks for more than a key"
fi

force_command="$(first forcecommand)"
[[ "$force_command" == "none" ]] \
  || answer "cannot tell" "ForceCommand $force_command runs for $user instead of a login shell"
chroot_dir="$(first chrootdirectory)"
[[ "$chroot_dir" == "none" ]] \
  || answer "cannot tell" "ChrootDirectory $chroot_dir applies to $user; this check does not look into it"
revoked_keys="$(first revokedkeys)"
[[ "$revoked_keys" == "none" ]] \
  || answer "cannot tell" "RevokedKeys $revoked_keys is set; this check does not read it"
use_pam="$(first usepam)"
[[ "$use_pam" == "yes" ]] \
  || answer "cannot tell" "UsePAM is ${use_pam:-not reported}; without PAM sshd refuses a locked account, which this check does not look at"
[[ "$(first permittty)" == "yes" ]] \
  || answer "cannot tell" "PermitTTY is no for $user; this check does not count a login without a terminal"
# sshd -T prints the list as sshd assembled it (servconf.c
# copy_set_server_options calls assemble_algorithms for a Match block as
# well); a list with +, -, ^ or a pattern in it is not compared by name.
accepted_list="$(first pubkeyacceptedalgorithms)"
if [[ "$accepted_list" == [-+^]* || "$accepted_list" == *[*?!]* ]]; then
  answer "cannot tell" "PubkeyAcceptedAlgorithms $accepted_list is not a plain list of names, which this check does not expand"
fi

# --- Match blocks sshd -T -C user= does not evaluate
config_unsure=""

# scan_config <file> <depth>: sets config_unsure when the file, or a file
# it includes, holds a Match line on another criterion than User, Group or
# All, or a Match, Include or AuthorizedKeysFile line this check cannot
# follow. sshd takes the keyword without its quotes (misc.c strdelim) and
# the arguments with quotes and backslash escapes resolved (misc.c
# argv_split); sshd -T prints an AuthorizedKeysFile entry without them
# (servconf.c dump_cfg_strarray_oneline), so an entry with a space cannot
# be told apart from two.
scan_config() {
  local file="$1" depth="$2" line keyword name rest token pattern included i
  local -a tokens matches
  if ((depth > 16)); then
    config_unsure="${config_unsure:-Include lines nest deeper than 16 levels}"
    return 0
  fi
  if [[ ! -f "$file" || ! -r "$file" ]]; then
    config_unsure="${config_unsure:-the configuration file $file cannot be read}"
    return 0
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -n "$line" && "$line" != \#* ]] || continue
    keyword="${line%%[[:space:]=]*}"
    name="${keyword//\"/}"
    case "${name,,}" in
      match | include | authorizedkeysfile) ;;
      *) continue ;;
    esac
    rest="${line:${#keyword}}"
    rest="${rest#"${rest%%[![:space:]]*}"}"
    rest="${rest#=}"
    if [[ "$keyword$rest" == *\"* || "$rest" == *\'* ]]; then
      config_unsure="${config_unsure:-$file holds a quoted $name line, which this check does not parse}"
      continue
    fi
    if [[ "$rest" == *\\* ]]; then
      config_unsure="${config_unsure:-$file holds $name with a backslash, which this check does not parse}"
      continue
    fi
    [[ "${name,,}" != "authorizedkeysfile" ]] || continue
    read -ra tokens <<<"$rest"
    if [[ "${name,,}" == "match" ]]; then
      i=0
      while ((i < ${#tokens[@]})); do
        token="${tokens[i]}"
        if [[ "$token" == \#* ]]; then
          break
        fi
        case "${token,,}" in
          all | user=* | group=*) ;;
          user | group) i=$((i + 1)) ;;
          *)
            config_unsure="${config_unsure:-$file holds Match ${token%%=*}, a block sshd -T -C user= does not evaluate}"
            break
            ;;
        esac
        i=$((i + 1))
      done
      continue
    fi
    for pattern in "${tokens[@]}"; do
      if [[ "$pattern" == \#* ]]; then
        break
      fi
      if [[ "$pattern" == "~"* ]]; then
        config_unsure="${config_unsure:-$file includes $pattern, which this check does not follow}"
        continue
      fi
      if [[ "$pattern" != /* ]]; then
        pattern="$SSHD_DIR/$pattern"
      fi
      shopt -s nullglob
      # Word splitting cannot happen (the pattern holds no whitespace);
      # the expansion is the glob sshd runs.
      # shellcheck disable=SC2206
      matches=($pattern)
      shopt -u nullglob
      for included in "${matches[@]}"; do
        scan_config "$included" $((depth + 1))
      done
    done
  done <"$file"
}

scan_config "$SSHD_CONFIG" 0
[[ -z "$config_unsure" ]] || answer "cannot tell" "$config_unsure"

# --- DenyUsers, AllowUsers, DenyGroups, AllowGroups (sshd_config(5): in
# this order; each that excludes the user ends the login)
refused=""
unsure=""

# A plain name: no pattern (* ? !), list (,) or USER@HOST form.
plain() {
  [[ -n "$1" ]] || return 1
  case "$1" in
    *'*'* | *'?'* | *'!'* | *','* | *'@'*) return 1 ;;
  esac
  return 0
}

# list_verdict <keyword> <allow|deny> <entries...>: tests the names in
# list_names against the entries; sets refused or unsure for this list.
list_verdict() {
  local keyword="$1" kind="$2" entry candidate listed=0 pattern=""
  shift 2
  (($#)) || return 0
  for entry in "$@"; do
    if plain "$entry"; then
      for candidate in "${list_names[@]}"; do
        if [[ "$entry" == "$candidate" ]]; then
          listed=1
        fi
      done
    elif [[ -z "$pattern" ]]; then
      pattern="$entry"
    fi
  done
  if [[ "$kind" == "deny" ]]; then
    if ((listed)); then
      refused="${refused:-$keyword lists $user or one of its groups}"
    elif [[ -n "$pattern" ]]; then
      unsure="${unsure:-$keyword holds $pattern, a pattern this check does not evaluate}"
    fi
  elif ((!listed)); then
    if [[ -n "$pattern" ]]; then
      unsure="${unsure:-$keyword holds $pattern, a pattern this check does not evaluate}"
    else
      refused="${refused:-$keyword does not list $user or one of its groups}"
    fi
  fi
}

mapfile -t deny_users < <(values denyusers)
mapfile -t allow_users < <(values allowusers)
mapfile -t deny_groups < <(values denygroups)
mapfile -t allow_groups < <(values allowgroups)
list_names=("$user")
list_verdict DenyUsers deny "${deny_users[@]}"
list_verdict AllowUsers allow "${allow_users[@]}"
if ((${#deny_groups[@]} || ${#allow_groups[@]})); then
  # The primary group and the supplementary groups, by name (sshd:
  # ga_init, getgrouplist(3)).
  if group_names="$(id -Gn -- "$user" 2>/dev/null)"; then
    read -ra list_names <<<"$group_names"
    list_verdict DenyGroups deny "${deny_groups[@]}"
    list_verdict AllowGroups allow "${allow_groups[@]}"
  else
    unsure="${unsure:-the groups of $user could not be read for DenyGroups and AllowGroups}"
  fi
fi
[[ -z "$refused" ]] || answer "no" "$refused"

# --- the key files
rsa_min="$(first requiredrsasize)"
rsa_min="${rsa_min:-1024}"
[[ "$rsa_min" =~ ^[0-9]+$ ]] || answer "cannot tell" "RequiredRSASize $rsa_min is not a number"
security_keys=no
if [[ "$(first pubkeyauthoptions)" == "none" ]]; then
  security_keys=yes
fi

# The path sshd makes of an AuthorizedKeysFile entry (expand_authorized_keys
# in auth.c): %% %h %u %U replaced, relative to the home. Fails on any
# other token.
expand_keys_file() {
  local rest="$1" out="" token
  while [[ "$rest" == *%* ]]; do
    out+="${rest%%\%*}"
    rest="${rest#*\%}"
    token="${rest:0:1}"
    case "$token" in
      %) out+="%" ;;
      h) out+="$home" ;;
      u) out+="$user" ;;
      U) out+="$uid" ;;
      *) return 1 ;;
    esac
    rest="${rest:1}"
  done
  out+="$rest"
  if [[ "$out" != /* ]]; then
    out="$home/$out"
  fi
  printf '%s\n' "$out"
}

# The functions below run in the bash that reads the key files with the
# user's ids (read_key_files). They know only their arguments and the
# KL_* variables of that bash.

# Whether $1 is one of the plain key types that count; sets shown to the
# type ssh-keygen -l shows for it.
plain_key_type() {
  case "$1" in
    ssh-ed25519) shown="ED25519" ;;
    ssh-rsa) shown="RSA" ;;
    ecdsa-sha2-nistp256 | ecdsa-sha2-nistp384 | ecdsa-sha2-nistp521) shown="ECDSA" ;;
    sk-ssh-ed25519@openssh.com) shown="ED25519-SK" ;;
    sk-ecdsa-sha2-nistp256@openssh.com) shown="ECDSA-SK" ;;
    *) return 1 ;;
  esac
  return 0
}

# The options that count (sshd(8), AUTHORIZED_KEYS FILE FORMAT); keywords
# are case-insensitive.
harmless_option() {
  case "${1,,}" in
    no-agent-forwarding | no-port-forwarding | no-x11-forwarding | no-user-rc) return 0 ;;
    agent-forwarding | port-forwarding | x11-forwarding | user-rc | pty) return 0 ;;
    no-touch-required) return 0 ;;
  esac
  return 1
}

# Whether PubkeyAcceptedAlgorithms takes a key of type $1.
algorithm_accepted() {
  local algorithm
  for algorithm in "${accepted_algorithms[@]}"; do
    case "$1" in
      ssh-rsa)
        case "$algorithm" in rsa-sha2-512 | rsa-sha2-256 | ssh-rsa) return 0 ;; esac
        ;;
      *)
        if [[ "$algorithm" == "$1" ]]; then
          return 0
        fi
        ;;
    esac
  done
  return 1
}

# strict_modes_problem <file>: nothing when StrictModes accepts the file,
# else why not (misc.c safe_path): the file and each directory above it up
# to the home, or up to /, owned by the user or root and not writable by
# group or others.
strict_modes_problem() {
  local real home_real dir owner mode
  real="$(realpath -e -- "$1" 2>/dev/null)" || {
    printf 'its real path cannot be resolved'
    return 0
  }
  home_real="$(realpath -e -- "$KL_HOME" 2>/dev/null || true)"
  read -r owner mode < <(stat -c '%u %a' -- "$real")
  if [[ "$owner" != 0 && "$owner" != "$KL_UID" ]] || (((8#$mode & 8#022) != 0)); then
    printf 'StrictModes refuses it: bad ownership or modes for %s' "$real"
    return 0
  fi
  dir="$real"
  while :; do
    dir="$(dirname -- "$dir")"
    if ! read -r owner mode < <(stat -c '%u %a' -- "$dir" 2>/dev/null); then
      printf 'StrictModes refuses it: %s cannot be read' "$dir"
      return 0
    fi
    if [[ "$owner" != 0 && "$owner" != "$KL_UID" ]] || (((8#$mode & 8#022) != 0)); then
      printf 'StrictModes refuses it: bad ownership or modes for the directory %s' "$dir"
      return 0
    fi
    if [[ -n "$home_real" && "$dir" == "$home_real" ]] || [[ "$dir" == "/" || "$dir" == "." ]]; then
      return 0
    fi
  done
}

# storage_problem <file>: nothing when the key file is on storage that is
# there at the next login as it is now, else why this check cannot tell.
# sshd reads the key file before any session of the login starts, so a
# file that is readable only while a session is open (an encrypted home
# unlocked at login, a file system mounted at login or one that needs a
# ticket of the session) may be gone for sshd at the next login:
# - in the home: /home/.ecryptfs/USER or HOME/.ecryptfs (eCryptfs), or
#   HOME.home or HOME.homedir (systemd-homed, homectl(1) --image-path);
# - the file and each directory above it on a file system of type
#   ecryptfs, fuseblk (every FUSE file system), nfs, cifs, smb, smb2,
#   autofs, afs, k-afs, coda, ceph or v9fs, or of a type stat does not
#   know, as stat -f -c %T names them (GNU coreutils stat(1));
# - a mount point at or below the home (stat -c %d differs from that of
#   the directory above it), which pam_mount and systemd-homed make;
# - .fscrypt at the root of the file system that holds the file (the
#   metadata of the fscrypt tool, which pam_fscrypt unlocks at login).
# Not seen: a home encrypted or mounted by other means than these, and
# whether a file system found here is in fact there at the next login.
storage_problem() {
  local real home_real marker dir parent fstype dev parent_dev fs_root=""
  real="$(realpath -e -- "$1" 2>/dev/null)" || {
    printf 'the real path of %s cannot be resolved' "$1"
    return 0
  }
  home_real="$(realpath -e -- "$KL_HOME" 2>/dev/null || true)"
  if [[ -n "$home_real" && "$real" == "$home_real"/* ]]; then
    for marker in "/home/.ecryptfs/$KL_USER" "$home_real/.ecryptfs" "$KL_HOME.home" "$KL_HOME.homedir"; do
      if [[ -e "$marker" || -L "$marker" ]]; then
        printf '%s is there: the home of %s may be encrypted and readable only while a session is open' \
          "$marker" "$KL_USER"
        return 0
      fi
    done
  fi
  dir="$real"
  while :; do
    fstype="$(stat -f -c %T -- "$dir" 2>/dev/null)" || {
      printf 'the file system of %s cannot be read' "$dir"
      return 0
    }
    case "$fstype" in
      ecryptfs | fuseblk | nfs | cifs | smb | smb2 | autofs | afs | k-afs | coda | ceph | v9fs | 'UNKNOWN '*)
        printf '%s is on a file system of type %s, which may not be there or readable at the next login' \
          "$dir" "$fstype"
        return 0
        ;;
    esac
    [[ "$dir" != "/" ]] || break
    parent="$(dirname -- "$dir")"
    if ! dev="$(stat -c %d -- "$dir" 2>/dev/null)" || ! parent_dev="$(stat -c %d -- "$parent" 2>/dev/null)"; then
      printf 'the device of %s cannot be read' "$dir"
      return 0
    fi
    if [[ "$dev" != "$parent_dev" ]]; then
      fs_root="${fs_root:-$dir}"
      if [[ -n "$home_real" && ("$dir" == "$home_real" || "$dir" == "$home_real"/*) ]]; then
        printf '%s is a mount point in the home of %s, which may be mounted only while a session is open' \
          "$dir" "$KL_USER"
        return 0
      fi
    fi
    dir="$parent"
  done
  fs_root="${fs_root:-/}"
  if [[ -e "${fs_root%/}/.fscrypt" ]]; then
    printf '%s/.fscrypt is there: files on that file system may be encrypted with fscrypt and readable only while a session is open' \
      "${fs_root%/}"
  fi
  return 0
}

# cut_options <line>: the options at the start of a line, cut as sshd cuts
# them (authfile.c sshkey_advance_past_options): they end at the first
# space or tab outside double quotes, and \" is no quote. Sets options and
# rest (what follows, spaces and tabs skipped); fails on a quote that is not
# closed, a line sshd refuses.
cut_options() {
  local text="$1" chunk quoted=0
  # Up to the next quote or backslash, outside quotes also space or tab (a
  # backslash in a bracket expression is a plain character, regex(7)).
  local in_quotes='^[^"\]*' outside='^[^"\[:blank:]]*'
  options=""
  while [[ -n "$text" ]]; do
    if ((quoted)); then
      [[ "$text" =~ $in_quotes ]]
    else
      [[ "$text" =~ $outside ]]
    fi
    chunk="${BASH_REMATCH[0]}"
    options+="$chunk"
    text="${text:${#chunk}}"
    case "$text" in
      '') break ;;
      '\"'*)
        options+='\"'
        text="${text:2}"
        ;;
      '\'*)
        options+='\'
        text="${text:1}"
        ;;
      '"'*)
        quoted=$((1 - quoted))
        options+='"'
        text="${text:1}"
        ;;
      *) break ;;
    esac
  done
  ((quoted == 0)) || return 1
  rest="${text#"${text%%[![:blank:]]*}"}"
  return 0
}

# line_verdict <line>: sets verdict to usable, restricted, rejected:<why>,
# or nothing when the line holds no key that counts; for a key, key_id to
# its fingerprint.
line_verdict() {
  local options="" rest type blob fingerprint bits option shown
  local -a fields opts
  verdict=""
  key_id=""
  read -ra fields <<<"$1"
  if plain_key_type "${fields[0]:-}"; then
    type="${fields[0]}"
    blob="${fields[1]:-}"
  else
    # sshd reads options first when the line does not start with a key
    # (auth2-pubkeyfile.c auth_check_authkey_line).
    cut_options "$1" || return 0
    read -ra fields <<<"$rest"
    type="${fields[0]:-}"
    blob="${fields[1]:-}"
    plain_key_type "$type" || return 0
  fi
  [[ "$blob" =~ ^AAAA[A-Za-z0-9+/]+={0,2}$ ]] || return 0
  # ssh-keygen -l prints "BITS FINGERPRINT COMMENT (TYPE)" (ssh-keygen.c,
  # fingerprint_one_key); only the type and the key go in.
  fingerprint="$(ssh-keygen -l -f - <<<"$type $blob" 2>/dev/null)" || return 0
  bits="${fingerprint%% *}"
  [[ "$bits" =~ ^[0-9]+$ && "$fingerprint" == *" ($shown)" ]] || return 0
  case "$type" in
    ecdsa-sha2-nistp*)
      [[ "$bits" == "${type#ecdsa-sha2-nistp}" ]] || return 0
      ;;
  esac
  key_id="${fingerprint#* }"
  key_id="${key_id%% *}"
  if [[ -n "$options" ]]; then
    # sshd refuses a line whose options end in a comma (auth-options.c
    # sshauthopt_parse: "unexpected end-of-options"), before it compares the
    # key: such a line holds no key for it.
    if [[ "$options" == *, ]]; then
      key_id=""
      return 0
    fi
    # An option with a value is quoted (command="...", from="..."): none of
    # those counts.
    if [[ "$options" == *\"* ]]; then
      verdict="restricted"
      return 0
    fi
    IFS=, read -ra opts <<<"$options"
    for option in "${opts[@]}"; do
      if ! harmless_option "$option"; then
        verdict="restricted"
        return 0
      fi
    done
  fi
  if ! algorithm_accepted "$type"; then
    verdict="rejected:PubkeyAcceptedAlgorithms does not accept $type"
  elif [[ "$type" == "ssh-rsa" ]] && ((bits < KL_RSA_MIN)); then
    verdict="rejected:RequiredRSASize $KL_RSA_MIN refuses an RSA key of $bits bits"
  elif [[ "$type" == sk-* && "$KL_SECURITY_KEYS" != "yes" ]]; then
    verdict="rejected:PubkeyAuthOptions is not none, and this check does not count a security key then"
  else
    verdict="usable"
  fi
  return 0
}

# key_side <file...>: prints one line, "found<TAB>FILE", "none<TAB>NOTE" or
# "unsure<TAB>WHY". Runs with the user's ids.
key_side() {
  local file content line note="" restricted=0 rejected="" problem verdict key_id stored="" hidden=""
  local -a lines accepted_algorithms
  # The keys of earlier lines that do not count, by fingerprint: sshd uses
  # the first line that holds the offered key and whose options do not
  # refuse the connection, in the files in their order, and reads no
  # further (auth2-pubkeyfile.c auth_check_authkeys_file and
  # auth_check_authkey_line, auth2-pubkey.c user_key_allowed).
  local -A held=()
  IFS=, read -ra accepted_algorithms <<<"$KL_ALGORITHMS"
  for file in "$@"; do
    # sshd's order (auth2-pubkeyfile.c auth_openfile, auth_secure_path):
    # open, a regular file, StrictModes, then the content.
    [[ -e "$file" ]] || continue
    if [[ ! -f "$file" ]]; then
      note="${note:-$file is not a regular file}"
      continue
    fi
    [[ -r "$file" ]] || continue
    if [[ "$KL_STRICT" == "yes" ]]; then
      problem="$(strict_modes_problem "$file")"
      if [[ -n "$problem" ]]; then
        note="${note:-$file: $problem}"
        continue
      fi
    fi
    content=""
    IFS= read -r -N "$((KL_MAX_BYTES + 1))" content <"$file" || true
    if ((${#content} > KL_MAX_BYTES)); then
      printf 'unsure\t%s is larger than %s bytes, more than this check reads\n' "$file" "$KL_MAX_BYTES"
      return 0
    fi
    content="${content%$'\n'}"
    mapfile -t lines <<<"$content"
    if ((${#lines[@]} > KL_MAX_LINES)); then
      printf 'unsure\t%s has more than %s lines, more than this check reads\n' "$file" "$KL_MAX_LINES"
      return 0
    fi
    for line in "${lines[@]}"; do
      # sshd skips only spaces and tabs before a key (misc.c skip_space);
      # a line that starts with another blank holds no key for it.
      line="${line#"${line%%[![:blank:]]*}"}"
      [[ -n "$line" && "$line" != \#* ]] || continue
      line_verdict "$line"
      case "$verdict" in
        usable)
          # The same key on an earlier line with options: sshd takes that
          # line, and what the login then runs is not known here.
          if [[ -n "${held["$key_id"]+set}" ]]; then
            hidden="${hidden:-a key in $file stands on an earlier line with options as well, and sshd uses the first line that holds the key}"
            continue
          fi
          # A key that may be gone for sshd at the next login does not
          # count; another file may still hold one that does.
          problem="$(storage_problem "$file")"
          if [[ -n "$problem" ]]; then
            stored="${stored:-$problem}"
            continue 2
          fi
          printf 'found\t%s\n' "$file"
          return 0
          ;;
        restricted)
          restricted=1
          held["$key_id"]=1
          ;;
        rejected:*)
          rejected="${rejected:-${verdict#rejected:}}"
          held["$key_id"]=1
          ;;
      esac
    done
  done
  if [[ -n "$hidden" ]]; then
    printf 'unsure\t%s\n' "$hidden"
    return 0
  fi
  if [[ -n "$stored" ]]; then
    printf 'unsure\t%s\n' "$stored"
    return 0
  fi
  if [[ -z "$note" ]]; then
    if ((restricted)); then
      note="keys with options that restrict the login, such as command= or from=, do not count"
    else
      note="$rejected"
    fi
  fi
  printf 'none\t%s\n' "$note"
}

KEY_SIDE="$(declare -f plain_key_type harmless_option algorithm_accepted strict_modes_problem \
  storage_problem cut_options line_verdict key_side)"

# read_key_files <file...>: key_side with the user's ids, under the time
# limit, with nothing to read from the caller and nothing to write to its
# standard error: that is harden's log and terminal, and the reading side
# runs as the user.
read_key_files() {
  local -a as_user=()
  if [[ "$(id -u)" != "$uid" ]]; then
    as_user=(setpriv "--reuid=$uid" "--regid=$gid" --init-groups --inh-caps=-all --)
  fi
  KL_HOME="$home" KL_USER="$user" KL_UID="$uid" KL_STRICT="$(first strictmodes)" \
    KL_ALGORITHMS="$(first pubkeyacceptedalgorithms)" KL_RSA_MIN="$rsa_min" \
    KL_SECURITY_KEYS="$security_keys" KL_MAX_BYTES="$MAX_KEY_FILE_BYTES" \
    KL_MAX_LINES="$MAX_KEY_FILE_LINES" \
    timeout -k 2 "$KEY_FILES_TIME_LIMIT" "${as_user[@]}" \
    bash -c "$KEY_SIDE"$'\ncd / || exit 1\nkey_side "$@"' read-key-files "$@" </dev/null 2>/dev/null
}

# service_problem: nothing when systemd starts sshd with no option this
# check does not see, else why it cannot tell (see the header). systemctl
# show prints ExecStart with its argv as the unit names it, variables not
# expanded, and EnvironmentFiles one file per line.
service_problem() {
  local unit text="" line argv word value env_file env_line starts=0
  local -a words
  for unit in ssh.service sshd.service; do
    if text="$(systemctl show -p LoadState -p ExecStart -p Environment -p EnvironmentFiles "$unit" 2>/dev/null)" \
      && [[ $'\n'"$text"$'\n' == *$'\nLoadState=loaded\n'* ]]; then
      break
    fi
    text=""
  done
  if [[ -z "$text" ]]; then
    printf 'systemd has neither ssh.service nor sshd.service loaded, so this check cannot see how sshd is started'
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in
      ExecStart=*)
        starts=$((starts + 1))
        if [[ "$line" != *'argv[]='* || "$line" == *'argv[]='*'argv[]='* ]]; then
          printf '%s has an ExecStart this check cannot read' "$unit"
          return 0
        fi
        argv="${line#*argv\[\]=}"
        argv="${argv%% ; ignore_errors=*}"
        read -ra words <<<"$argv"
        if [[ "${words[0]:-}" != */sshd ]]; then
          printf '%s starts %s, not sshd itself' "$unit" "${words[0]:-nothing}"
          return 0
        fi
        for word in "${words[@]:1}"; do
          case "$word" in
            -D | '$SSHD_OPTS' | '${SSHD_OPTS}') ;;
            *)
              printf '%s starts sshd as %s, with options this check does not see' "$unit" "$argv"
              return 0
              ;;
          esac
        done
        ;;
      Environment=*SSHD_OPTS=*)
        value="${line#*SSHD_OPTS=}"
        if [[ -n "$value" && "$value" != ' '* ]]; then
          printf 'the Environment of %s sets SSHD_OPTS, options for sshd this check does not see' "$unit"
          return 0
        fi
        ;;
      EnvironmentFiles=*)
        env_file="${line#EnvironmentFiles=}"
        env_file="${env_file% (ignore_errors=*)}"
        [[ -e "$env_file" ]] || continue
        if [[ ! -f "$env_file" || ! -r "$env_file" ]]; then
          printf '%s, an EnvironmentFile of %s, cannot be read' "$env_file" "$unit"
          return 0
        fi
        while IFS= read -r env_line || [[ -n "$env_line" ]]; do
          [[ "$env_line" =~ ^[[:blank:]]*(export[[:blank:]]+)?SSHD_OPTS[[:blank:]]*= ]] || continue
          value="${env_line#*=}"
          value="${value//[\"\'[:space:]]/}"
          if [[ -n "$value" ]]; then
            printf 'SSHD_OPTS in %s gives sshd options this check does not see' "$env_file"
            return 0
          fi
        done <"$env_file"
        ;;
    esac
  done <<<"$text"
  if ((starts != 1)); then
    printf '%s has no single ExecStart this check can read' "$unit"
  fi
  return 0
}

command -v ssh-keygen >/dev/null 2>&1 \
  || answer "cannot tell" "ssh-keygen is not installed, so the keys cannot be read"

read -ra key_file_entries <<<"$(first authorizedkeysfile)"
checked_files=()
other_source=""
for key_file_entry in "${key_file_entries[@]}"; do
  [[ "$key_file_entry" != "none" ]] || continue
  if [[ "$key_file_entry" == *'*'* || "$key_file_entry" == *'?'* || "$key_file_entry" == *'['* ]]; then
    other_source="${other_source:-AuthorizedKeysFile $key_file_entry, a wildcard this check does not expand}"
    continue
  fi
  if ! key_file="$(expand_keys_file "$key_file_entry")"; then
    other_source="${other_source:-AuthorizedKeysFile $key_file_entry, with a token this check does not know}"
    continue
  fi
  checked_files+=("$key_file")
done

key_kind=""
key_detail=""
if ((${#checked_files[@]})); then
  key_rc=0
  key_result="$(read_key_files "${checked_files[@]}")" || key_rc=$?
  case "$key_rc" in
    0) ;;
    124 | 137)
      answer "cannot tell" "reading the key files of $user took longer than $KEY_FILES_TIME_LIMIT s"
      ;;
    *)
      answer "cannot tell" "the key files of $user could not be read with its ids (exit $key_rc)"
      ;;
  esac
  IFS=$'\t' read -r key_kind key_detail <<<"$key_result" || true
  case "$key_kind" in
    found)
      [[ -z "$unsure" ]] || answer "cannot tell" "$unsure"
      service_note="$(service_problem)"
      [[ -z "$service_note" ]] || answer "cannot tell" "$service_note"
      answer "yes" "$user can log in over SSH with a key from $key_detail"
      ;;
    unsure)
      answer "cannot tell" "$key_detail"
      ;;
    none) ;;
    *)
      answer "cannot tell" "reading the key files of $user gave no answer"
      ;;
  esac
fi

authorized_keys_command="$(first authorizedkeyscommand)"
if [[ -z "$other_source" && "$authorized_keys_command" != "none" ]]; then
  other_source="AuthorizedKeysCommand $authorized_keys_command, which this check does not run"
fi
trusted_user_ca_keys="$(first trustedusercakeys)"
if [[ -z "$other_source" && "$trusted_user_ca_keys" != "none" ]]; then
  other_source="TrustedUserCAKeys $trusted_user_ca_keys, certificates this check does not evaluate"
fi

if ((${#checked_files[@]})); then
  files_text="$(printf '%s, ' "${checked_files[@]}")"
  why="$user has no usable public key in ${files_text%, }"
else
  why="AuthorizedKeysFile names no file for $user"
fi
if [[ -n "$key_detail" ]]; then
  why+=" ($key_detail)"
fi
if [[ -n "$other_source" ]]; then
  answer "cannot tell" "$why, and keys may come from $other_source"
fi
answer "no" "$why"
