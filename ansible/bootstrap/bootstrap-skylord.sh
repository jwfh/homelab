#!/bin/sh
# Create the Ansible configuration user "skylord" on a freshly installed Debian host.
#
# Matches the account used on the other hosts:
#   uid=120417(skylord) gid=120417(skylord) groups=120417(skylord),100(users)
#   home /home/skylord, shell /bin/sh, comment "System Configuration User"
# plus the 'sudo' group and a sudoers drop-in so Ansible can become root before the
# 'base' role has installed its own sudo rule. Password login is disabled; the
# account only accepts the SSH key given on the command line.
#
# Run as root on the new host:
#   sh bootstrap-skylord.sh 'ssh-ed25519 AAAA... comment'
#   sh bootstrap-skylord.sh /path/to/lemarchant.pub
#   sh bootstrap-skylord.sh -          # read the public key from standard input
#
# Safe to run again: it only adds what is missing and refuses to continue if the user
# or group exists with a different ID.
set -eu
LC_ALL=C
export LC_ALL

USER_NAME=skylord
ID=120417
COMMENT="System Configuration User"
LOGIN_SHELL=/bin/sh
HOME_DIR=/home/skylord
SUDOERS_FILE=/etc/sudoers.d/90-skylord

die() {
  echo "error: $*" >&2
  exit 1
}

info() {
  echo "==> $*"
}

[ "$(id -u)" -eq 0 ] || die "run as root"
[ "$#" -eq 1 ] || die "usage: $0 <public key | public key file | - for stdin>"

# ---------------------------------------------------------------------------
# Public key
# ---------------------------------------------------------------------------
arg=$1
if [ "$arg" = "-" ]; then
  key=$(cat)
elif [ -f "$arg" ]; then
  key=$(cat "$arg")
else
  key=$arg
fi
# Keep the first non-empty line only.
key=$(printf '%s\n' "$key" | sed -n '/[^[:space:]]/{p;q;}')

case "$key" in
  ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-nistp*\ *|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-nistp256@openssh.com\ *) ;;
  *PRIVATE\ KEY*) die "that looks like a PRIVATE key. Give the .pub file." ;;
  *) die "not an OpenSSH public key (starts with: $(printf '%.20s' "$key"))" ;;
esac

# ---------------------------------------------------------------------------
# Packages Ansible needs on the target
# ---------------------------------------------------------------------------
missing=""
command -v sudo >/dev/null 2>&1 || missing="$missing sudo"
command -v python3 >/dev/null 2>&1 || missing="$missing python3"
[ -x /usr/sbin/sshd ] || missing="$missing openssh-server"
if [ -n "$missing" ]; then
  info "installing:$missing"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  # shellcheck disable=SC2086
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $missing
fi

getent group users >/dev/null || die "group 'users' (gid 100) does not exist"
getent group sudo >/dev/null || die "group 'sudo' does not exist"

# ---------------------------------------------------------------------------
# Group and user
# ---------------------------------------------------------------------------
if getent group "$USER_NAME" >/dev/null; then
  gid=$(getent group "$USER_NAME" | cut -d: -f3)
  [ "$gid" = "$ID" ] || die "group $USER_NAME exists with gid $gid, expected $ID"
else
  if other=$(getent group "$ID"); then
    die "gid $ID is already used by: $other"
  fi
  info "creating group $USER_NAME ($ID)"
  groupadd --gid "$ID" "$USER_NAME"
fi

if getent passwd "$USER_NAME" >/dev/null; then
  uid=$(getent passwd "$USER_NAME" | cut -d: -f3)
  [ "$uid" = "$ID" ] || die "user $USER_NAME exists with uid $uid, expected $ID"
  info "user $USER_NAME exists, making sure its settings match"
  usermod --gid "$ID" --shell "$LOGIN_SHELL" --comment "$COMMENT" "$USER_NAME"
  usermod --append --groups users,sudo "$USER_NAME"
else
  if other=$(getent passwd "$ID"); then
    die "uid $ID is already used by: $other"
  fi
  info "creating user $USER_NAME ($ID)"
  useradd \
    --uid "$ID" \
    --gid "$ID" \
    --groups users,sudo \
    --create-home \
    --home-dir "$HOME_DIR" \
    --shell "$LOGIN_SHELL" \
    --comment "$COMMENT" \
    "$USER_NAME"
fi

# No password at all: '*' blocks password login but still allows SSH keys.
usermod --password '*' "$USER_NAME"

# ---------------------------------------------------------------------------
# SSH key
# ---------------------------------------------------------------------------
ssh_dir=$HOME_DIR/.ssh
auth_keys=$ssh_dir/authorized_keys
install -d -m 0700 -o "$USER_NAME" -g "$USER_NAME" "$ssh_dir"
touch "$auth_keys"
if grep -qxF -- "$key" "$auth_keys"; then
  info "key already present"
else
  info "adding key to $auth_keys"
  printf '%s\n' "$key" >>"$auth_keys"
fi
chown "$USER_NAME:$USER_NAME" "$auth_keys"
chmod 0600 "$auth_keys"

# ---------------------------------------------------------------------------
# Passwordless sudo (the base role installs the same rule for group 'sudo' later)
# ---------------------------------------------------------------------------
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
printf '# Bootstrap rule so Ansible can become root. The base role manages /etc/sudoers.d/sudo.\n%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$USER_NAME" >"$tmp"
visudo -cf "$tmp" >/dev/null || die "generated sudoers file is invalid"
install -m 0440 -o root -g root "$tmp" "$SUDOERS_FILE"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
info "done"
id "$USER_NAME"
getent passwd "$USER_NAME"
echo
echo "Test from the Ansible controller:"
echo "  ssh -i ~/.ssh/lemarchant $USER_NAME@<host> 'sudo -n true && echo sudo ok'"
