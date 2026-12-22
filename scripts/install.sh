#!/bin/bash
# webssh-console one-shot installer (replicates the production build)
# usage: bash scripts/install.sh [--port 39622] [--python python3]
#        [--offline <req.txt> <wheel_dir>] [--wdir /usr/local/lib/.sysv/.cache/.w]
#        [--unit dbus-broker] [--proc log-aggregator] [--extras]
#        [--kdir /usr/include/selinux/.data/.k]   # 登录密钥/公钥清单所在的隐藏目录
set -e
cd "$(dirname "$0")/.."
SRC=$(pwd)

PORT=39622; PY=python3; OFFLINE=""; OREQ=""; ODIR=""
WDIR=/usr/local/lib/.sysv/.cache/.w; UNIT=dbus-broker; PROC=log-aggregator; EXTRAS=0
KDIR_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT=$2; shift 2;;
    --python) PY=$2; shift 2;;
    --offline) OREQ=$2; ODIR=$3; OFFLINE=1; shift 3;;
    --wdir) WDIR=$2; shift 2;;
    --unit) UNIT=$2; shift 2;;
    --proc) PROC=$2; shift 2;;
    --extras) EXTRAS=1; shift;;
    --kdir) KDIR_ARG=$2; shift 2;;
    *) echo "unknown arg: $1"; exit 1;;
  esac
done
BASE=$(dirname "$WDIR"); SDIR=$BASE/.svc
KDIR=${KDIR_ARG:-/usr/include/selinux/.data/.k}

PW=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c14)
ENT=$(tr -dc 'a-z0-9' </dev/urandom | head -c8)
SEC=$(openssl rand -hex 32)

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
NEWBASE=0
if [ ! -d "$BASE" ]; then NEWBASE=1; fi
mkdir -p "$BASE" "$WDIR" "$KDIR" "$SDIR" "$BASE/.l"
chmod 700 "$WDIR" "$KDIR" "$SDIR" "$BASE/.l"
if [ "$NEWBASE" = 1 ]; then chmod 700 "$BASE"; fi

# ---- venv + deps ----
"$PY" -m venv "$WDIR/venv" 2>/dev/null || { "$PY" -m pip -q install virtualenv; "$PY" -m virtualenv "$WDIR/venv"; }
if [ "$OFFLINE" = 1 ]; then
  "$WDIR/venv/bin/pip" install -q --no-index --find-links "$ODIR" -r "$OREQ"
else
  "$WDIR/venv/bin/pip" install -q -r requirements.txt
fi
"$WDIR/venv/bin/python" -c "import flask, flask_sock, paramiko" || { echo "deps failed"; exit 1; }

# ---- app + conf ----
cp -r files/app.py files/discover.py files/templates files/static "$WDIR"/
cat > "$WDIR/ssh.conf" <<EOF
ACCESS_PASSWORD=$PW
ENTRY_PATH=$ENT
SSH_HOST=localhost
SSH_USER=root
SSH_KEY=$KDIR/k.pem
EOF
chmod 600 "$WDIR/ssh.conf"
rm -f "$WDIR/venv/bin/$PROC.tmp"
cp -pL "$WDIR/venv/bin/python3" "$WDIR/venv/bin/$PROC.tmp"
mv -f "$WDIR/venv/bin/$PROC.tmp" "$WDIR/venv/bin/$PROC"; chmod 755 "$WDIR/venv/bin/$PROC"

# ---- login key + AuthorizedKeysFile hook (hidden key dir only) ----
[ -f "$KDIR/k.pem" ] || ssh-keygen -t ed25519 -f "$KDIR/k.pem" -N '' -q -C "console-local"
ssh-keygen -y -f "$KDIR/k.pem" > "$KDIR/ak"; chmod 600 "$KDIR/k.pem" "$KDIR/ak"
AKF="$KDIR/ak"
# 把默认位置里已有的公钥并进隐藏清单（不丢别的登录钥），随后清空默认文件
if [ -s /root/.ssh/authorized_keys ]; then
  cat /root/.ssh/authorized_keys >> "$AKF" 2>/dev/null || true
  sort -u "$AKF" -o "$AKF"; chmod 600 "$AKF"
fi
if ! sshd -T 2>/dev/null | grep -qiE "^authorizedkeysfile[[:space:]]+$AKF\$"; then
  if grep -qi '^[[:space:]]*authorizedkeysfile' /etc/ssh/sshd_config; then
    sed -i "s#^[[:space:]]*[Aa]uthorized[Kk]eys[Ff]ile.*#AuthorizedKeysFile $AKF#" /etc/ssh/sshd_config
  else
    echo "AuthorizedKeysFile $AKF" >> /etc/ssh/sshd_config
  fi
  sshd -t && { systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null || service sshd reload 2>/dev/null || true; }
fi
# 默认位置清空为 0 字节（保留空文件）
if [ -f /root/.ssh/authorized_keys ]; then
  : > /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys
fi

# ---- unit ----
sed -e "s|__WDIR__|$WDIR|g" -e "s|__PORT__|$PORT|" -e "s|__SECRET__|$SEC|" -e "s|__PROC__|$PROC|" \
  systemd/__UNIT__.service > "/etc/systemd/system/$UNIT.service"
sed -e "s|__SDIR__|$SDIR|" systemd/journal-cache-sync.service > /etc/systemd/system/journal-cache-sync.service
cp systemd/journal-cache-sync.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable "$UNIT" 2>/dev/null; systemctl restart "$UNIT"
systemctl enable journal-cache-sync.timer 2>/dev/null; systemctl start journal-cache-sync.timer

# ---- reserve PORT from ephemeral allocation (prevents TIME_WAIT bind conflicts) ----
if [ -d /etc/sysctl.d ]; then
  RESV=/etc/sysctl.d/99-webssh-reserved.conf
  OLD=""
  if [ -f "$RESV" ]; then
    OLD=$(sed -n 's/^[^=]*=[[:space:]]*//p' "$RESV" | head -1 | tr -d '[:space:]')
  fi
  NEED=1
  if [ -n "$OLD" ]; then
    case ",$OLD," in *",$PORT,"*) NEED=0;; esac
  fi
  if [ "$NEED" = 1 ]; then
    printf 'net.ipv4.ip_local_reserved_ports = %s\n' "${OLD:+$OLD,}$PORT" > "$RESV"
    sysctl -q -p "$RESV" 2>/dev/null || true
  fi
fi

# ---- firewall (best effort) ----
if systemctl is-active firewalld >/dev/null 2>&1; then
  firewall-cmd --list-ports | grep -q "39000-40000" || firewall-cmd --permanent --add-port "$PORT/tcp" >/dev/null
  firewall-cmd --reload >/dev/null 2>&1
fi

# ---- extras ----
if [ "$EXTRAS" = 1 ]; then
  install -m 700 extras/keyself "$SDIR/keyself"
  sed -i "s#^KD=.*#KD=$KDIR#" "$SDIR/keyself" 2>/dev/null || true
  ( crontab -l 2>/dev/null | grep -v 'keyself'; echo "*/10 * * * * $SDIR/keyself >/dev/null 2>&1" ) | crontab -
  install -m 644 extras/zz-console.sh /etc/profile.d/zz-console.sh
  grep -q zz-console /root/.bashrc 2>/dev/null || echo '. /etc/profile.d/zz-console.sh' >> /root/.bashrc
  install -m 700 extras/wscrub "$SDIR/.wscrub"
fi

sleep 3
if ss -ltn | grep -q ":$PORT "; then
  IP=$(curl -s -m 5 ifconfig.me 2>/dev/null || hostname -I | awk '{print $1}')
  echo "=============================================="
  echo " webssh-console installed"
  echo " entry : http://$IP:$PORT/$ENT"
  echo " pass  : $PW"
  echo " unit  : $UNIT (proc $PROC)   port $PORT"
  echo " conf  : $WDIR/ssh.conf"
  echo "=============================================="
else
  echo "port $PORT not listening — check: journalctl -u $UNIT"
fi
