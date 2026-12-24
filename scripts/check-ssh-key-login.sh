#!/usr/bin/env bash
# check-ssh-key-login.sh - can this user log in over SSH with a key on this
# machine? It reads and changes nothing else.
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
#   cannot tell: <why>    exit 1, it cannot be told
# A usage error prints the usage on standard error and exits 2. Diagnostics,
# such as sshd's own messages, go to standard error.
#
# harden asks it before it touches SSH and applies the SSH baseline only on
# yes: the baseline switches password login and root login off, so in doubt
# the answer is not yes. What counts follows OpenSSH 10.2p1 (sshd(8),
# sshd_config(5), and its sources auth.c allowed_user, auth2-pubkey.c,
# auth2-pubkeyfile.c, misc.c safe_path):
#
# - The account exists, is not root (uid 0: the baseline sets
#   PermitRootLogin no) and has a home directory and a login shell that
#   sshd accepts: a regular file with an execute bit, /bin/sh when the
#   field is empty. nologin and false count as no shell: they end the
#   session at once.
# - sshd is installed and sshd -T -C user=USER prints the configuration
#   that applies to USER (it needs root; Match blocks on address, host or
#   port do not apply in this test mode, sshd(8) -C).
# - PubkeyAuthentication yes; AuthenticationMethods any or a list that is
#   exactly publickey; no ForceCommand and no ChrootDirectory (both
#   "cannot tell": the login then is not a shell on this machine).
# - DenyUsers, AllowUsers, DenyGroups, AllowGroups: plain names are
#   evaluated; a pattern (* ? !), a list (,) or a USER@HOST form is not,
#   and makes the answer "cannot tell" unless a plain name already decides.
# - One of the AuthorizedKeysFile files (tokens %%, %h, %u, %U; relative
#   paths below the home) holds a usable key: a line that ssh-keygen -l
#   reads as a public key, of a type PubkeyAcceptedAlgorithms accepts, and
#   without options that restrict the login. Options that count: only
#   those that switch forwarding, ~/.ssh/rc or a pty on or off, and
#   no-touch-required. Every other option (command=, from=, expiry-time=,
#   restrict, no-pty, verify-required, cert-authority, ...) makes the line
#   not count. The file is read with the user's ids, as sshd reads it.
# - With StrictModes yes the file and every directory up to the home (or
#   up to / for a file outside it) are owned by the user or root and not
#   writable by group or others.
# - Keys that may come from elsewhere (AuthorizedKeysCommand,
#   TrustedUserCAKeys, a wildcard or an unknown token in AuthorizedKeysFile)
#   are not evaluated: without a key in a file the answer is "cannot tell".
#
# Not checked: account or password expiry, PAM account rules, and Match
# blocks that depend on the client's address.

set -euo pipefail

PROG="${0##*/}"

usage() {
  printf 'Usage: %s [USER]\n' "$PROG" >&2
  printf 'Prints one line, yes, no or cannot tell and why; exit 0 for yes, 1 otherwise, 2 for a usage error.\n' >&2
  exit 2
}

# answer <yes|no|cannot tell> <why> - the one line, then the exit code.
answer() {
  printf '%s: %s\n' "$1" "$2"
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
effective="$(sshd -T -C "user=$user")" \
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
  forcecommand chrootdirectory; do
  [[ -n "$(first "$keyword")" ]] \
    || answer "cannot tell" "sshd -T -C user=$user did not report $keyword"
done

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

# list_verdict <keyword> <allow|deny> <names...>: the names to test come
# after "--". Sets refused or unsure for this list.
list_verdict() {
  local keyword="$1" kind="$2" entry listed=0 pattern=""
  shift 2
  local -a entries=() names=()
  while (($#)) && [[ "$1" != "--" ]]; do
    entries+=("$1")
    shift
  done
  shift
  names=("$@")
  ((${#entries[@]})) || return 0
  for entry in "${entries[@]}"; do
    if plain "$entry"; then
      local candidate
      for candidate in "${names[@]}"; do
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
list_verdict DenyUsers deny "${deny_users[@]}" -- "$user"
list_verdict AllowUsers allow "${allow_users[@]}" -- "$user"
if ((${#deny_groups[@]} || ${#allow_groups[@]})); then
  # The primary group and the supplementary groups, by name (sshd:
  # ga_init, getgrouplist(3)).
  if group_names="$(id -Gn -- "$user" 2>/dev/null)"; then
    read -ra user_groups <<<"$group_names"
    list_verdict DenyGroups deny "${deny_groups[@]}" -- "${user_groups[@]}"
    list_verdict AllowGroups allow "${allow_groups[@]}" -- "${user_groups[@]}"
  else
    unsure="${unsure:-the groups of $user could not be read for DenyGroups and AllowGroups}"
  fi
fi
[[ -z "$refused" ]] || answer "no" "$refused"

# --- the keys
strict_modes="$(first strictmodes)"
IFS=, read -ra accepted_algorithms <<<"$(first pubkeyacceptedalgorithms)"

# Whether PubkeyAcceptedAlgorithms takes a key of type $1. An RSA key signs
# with rsa-sha2-512, rsa-sha2-256 or ssh-rsa.
algorithm_accepted() {
  local algorithm
  for algorithm in "${accepted_algorithms[@]}"; do
    case "$1" in
      ssh-rsa)
        case "$algorithm" in rsa-sha2-512 | rsa-sha2-256 | ssh-rsa) return 0 ;; esac
        ;;
      *)
        [[ "$algorithm" == "$1" ]] && return 0
        ;;
    esac
  done
  return 1
}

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
  home_real="$(realpath -e -- "$home" 2>/dev/null || true)"
  if [[ ! -f "$real" ]]; then
    printf '%s is not a regular file' "$real"
    return 0
  fi
  read -r owner mode < <(stat -c '%u %a' -- "$real")
  if [[ "$owner" != 0 && "$owner" != "$uid" ]] || (((8#$mode & 8#022) != 0)); then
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
    if [[ "$owner" != 0 && "$owner" != "$uid" ]] || (((8#$mode & 8#022) != 0)); then
      printf 'StrictModes refuses it: bad ownership or modes for the directory %s' "$dir"
      return 0
    fi
    [[ -n "$home_real" && "$dir" == "$home_real" ]] && return 0
    [[ "$dir" == "/" || "$dir" == "." ]] && return 0
  done
}

# The content of file $1 as the user reads it: sshd opens the file with the
# user's ids (temporarily_use_uid in auth2-pubkey.c). Fails when the user
# cannot read it.
read_as_user() {
  if [[ "$(id -u)" == "$uid" ]]; then
    cat -- "$1"
  else
    setpriv --reuid="$uid" --regid="$gid" --init-groups --inh-caps=-all -- cat -- "$1"
  fi
}

# The options that do not restrict a login to a shell (sshd(8),
# AUTHORIZED_KEYS FILE FORMAT): forwarding, ~/.ssh/rc and a pty switched on
# or off, and no-touch-required, which only drops a check. verify-required
# adds one (a PIN on a FIDO key) and does not count. Keywords are
# case-insensitive.
harmless_option() {
  case "${1,,}" in
    no-agent-forwarding | no-port-forwarding | no-x11-forwarding | no-user-rc) return 0 ;;
    agent-forwarding | port-forwarding | x11-forwarding | user-rc | pty) return 0 ;;
    no-touch-required) return 0 ;;
  esac
  return 1
}

# usable_keys <content>: sets usable_count to the number of lines that
# count as a usable key, and restricted_lines and rejected_types for the
# reason. It runs in this shell, not in a subshell, so that they stay set.
usable_keys() {
  local line first_field key_type option
  local -a options
  usable_count=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -n "$line" && "$line" != \#* ]] || continue
    # ssh-keygen -l reads authorized_keys lines, options included, and
    # fails when the input holds no public key (ssh-keygen.c,
    # do_fingerprint); "-" is standard input. A line without a key is no
    # key, whatever else it holds.
    if ! ssh-keygen -l -f - <<<"$line" >/dev/null 2>&1; then
      continue
    fi
    first_field="${line%%[[:space:]]*}"
    if [[ "$first_field" =~ ^(ssh-|ecdsa-|sk-) ]]; then
      key_type="$first_field"
    else
      # An options field. A value is always quoted (command="...",
      # from="..."), so a quote means an option with a value: none of
      # those counts.
      if [[ "$first_field" == *\"* ]]; then
        restricted_lines=$((restricted_lines + 1))
        continue
      fi
      IFS=, read -ra options <<<"$first_field"
      for option in "${options[@]}"; do
        if ! harmless_option "$option"; then
          restricted_lines=$((restricted_lines + 1))
          continue 2
        fi
      done
      key_type="${line#"$first_field"}"
      key_type="${key_type#"${key_type%%[![:space:]]*}"}"
      key_type="${key_type%%[[:space:]]*}"
    fi
    if ! algorithm_accepted "$key_type"; then
      rejected_types="${rejected_types:-$key_type}"
      continue
    fi
    usable_count=$((usable_count + 1))
  done <<<"$1"
}

command -v ssh-keygen >/dev/null 2>&1 \
  || answer "cannot tell" "ssh-keygen is not installed, so the keys cannot be read"

read -ra key_file_entries <<<"$(first authorizedkeysfile)"
checked_files=()
file_problem=""
usable_count=0
restricted_lines=0
rejected_types=""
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
  [[ -e "$key_file" ]] || continue
  if ! content="$(read_as_user "$key_file" 2>/dev/null)"; then
    file_problem="${file_problem:-$user cannot read $key_file}"
    continue
  fi
  if [[ "$strict_modes" == "yes" ]]; then
    problem="$(strict_modes_problem "$key_file")"
    if [[ -n "$problem" ]]; then
      file_problem="${file_problem:-$key_file: $problem}"
      continue
    fi
  fi
  usable_keys "$content"
  if ((usable_count > 0)); then
    if [[ -n "$unsure" ]]; then
      answer "cannot tell" "$unsure"
    fi
    answer "yes" "$user can log in over SSH with a key from $key_file"
  fi
done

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
if [[ -n "$file_problem" ]]; then
  why+=" ($file_problem)"
elif ((restricted_lines)); then
  why+=" (keys with options that restrict the login, such as command= or from=, do not count)"
elif [[ -n "$rejected_types" ]]; then
  why+=" (PubkeyAcceptedAlgorithms does not accept $rejected_types)"
fi
if [[ -n "$other_source" ]]; then
  answer "cannot tell" "$why, and keys may come from $other_source"
fi
answer "no" "$why"
