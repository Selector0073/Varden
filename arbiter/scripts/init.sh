#! Need recheck
#!/bin/bash
# Varden arbiter installer / first-time setup.

#* curl -fsSL https://raw.githubusercontent.com/Selector0073/Varden/main/arbiter/scripts/init.sh | bash



set -euo pipefail

INSTALL_DIR="/opt/arbiter"
BIN_DIR="$(cd "$(dirname "$0")" 2>/dev/null && pwd)"
WORKER_USER="worker"

#* GitHub release tarball used when bootstrapping from a piped URL.
GIT_USER="Selector0073"
GIT_REPO="Varden"
RELEASE_URL="https://github.com/${GIT_USER}/${GIT_REPO}/releases/latest/download/arbiter.tar.gz"



#* ------------------------------------------------------------------------- *#
#* 1. Require root - the installer and the arbiter service run as root.      *#
#* ------------------------------------------------------------------------- *#
if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root (e.g. via 'sudo bash init.sh' or piping from curl as root)." >&2
    exit 1
fi

#* ------------------------------------------------------------------------- *#
#* 2. Bootstrap when piped - download the release and re-exec from it.       *#
#* ------------------------------------------------------------------------- *#
if [[ ! -f "${BIN_DIR}/install_software.sh" || ! -f "${BIN_DIR}/init.sh" ]]; then
    echo "Sibling scripts not found locally; bootstrapping from the latest release..."

    STAGE="$(mktemp -d)"
    trap 'rm -rf "$STAGE"' EXIT

    if ! command -v curl &>/dev/null; then
        echo "curl is not installed; please run this script from a local checkout." >&2
        exit 1
    fi

    #* Download and unpack the release tarball into the staging dir.
    curl -fsSL "$RELEASE_URL" -o "$STAGE/arbiter.tar.gz"
    tar -xzf "$STAGE/arbiter.tar.gz" -C "$STAGE"

    #* Locate the extracted init.sh (release puts scripts at the tarball root).
    local_init="$(find "$STAGE" -maxdepth 2 -name init.sh -type f | head -n1)"
    if [[ -z "$local_init" ]]; then
        echo "The release tarball does not contain init.sh." >&2
        exit 1
    fi

    #* Re-exec the extracted copy now that all sibling scripts are present.
    exec bash "$local_init"
fi

#* ------------------------------------------------------------------------- *#
#* 3. Source the sibling helper libraries.                                    *#
#* ------------------------------------------------------------------------- *#
source "${BIN_DIR}/install_software.sh"
source "${BIN_DIR}/setup.sh"

#* ------------------------------------------------------------------------- *#
#* 4. Check the OS family and run an initial upgrade.                         *#
#* ------------------------------------------------------------------------- *#
HOST_ID_LIKE=$(. /etc/os-release && echo "${ID_LIKE:-$ID}")
if [[ "$HOST_ID_LIKE" != *debian* && "$HOST_ID_LIKE" != *fedora* ]]; then
    echo "Your OS is not supported. Only Debian- or Fedora-based systems are supported." >&2
    exit 1
fi

os_setup "$HOST_ID_LIKE"

#* ------------------------------------------------------------------------- *#
#* 5. Install all application files into /opt/arbiter.                        *#
#* ------------------------------------------------------------------------- *#
mkdir -p "$INSTALL_DIR"
INSTALLED=0

#* Copy every regular file from the release dir, excluding the installer
#* scripts (*.sh) and the freshly generated config.toml.
for f in "${BIN_DIR}"/*; do
    #* Skip directories, scripts, and the config we generate below.
    [[ -f "$f" ]] || continue
    case "$(basename "$f")" in
        *.sh|config.toml) continue ;;
    esac
    cp -a "$f" "$INSTALL_DIR/"
    chmod +x "$INSTALL_DIR/$(basename "$f")"
    INSTALLED=1
done

if [[ "$INSTALLED" -eq 0 ]]; then
    echo "No application files found in ${BIN_DIR}. Build the project first (make release-arbiter)." >&2
    exit 1
fi

#* ------------------------------------------------------------------------- *#
#* 6. Create the base config file (prompt for metric retention + interval).   *#
#* ------------------------------------------------------------------------- *#
if [[ ! -f config.toml ]]; then
    read -r -p "How long should metrics be retained (seconds): " metric_max_age_sec
    metric_max_age_sec=${metric_max_age_sec:-604800}

    #* How often mailer/metric should run (n minutes); used by the .timers.
    read -r -p "How often should mailer/metric run (minutes): " interval_min
    interval_min=${interval_min:-5}

    cat > config.toml <<EOF
project_name=varden
host_id_like=${HOST_ID_LIKE}
version=v0.1
processes=
last_metric_clean=0
metric_max_age_sec=${metric_max_age_sec}
interval_min=${interval_min}
# Connector (client command channel). Set connector_allow_file to a file of
# client public keys, one per line; the connector refuses to start with none.
connector_bind=0.0.0.0
connector_port=7447
connector_identity=/root/.connector/server.key
connector_allow_file=/root/.connector/allowed_keys
EOF
fi

#* ------------------------------------------------------------------------- *#
#* 7. Install the failure-reporter template unit (one-shot per failed unit).  *#
#* ------------------------------------------------------------------------- *#
cat > /etc/systemd/system/failure_reporter@.service <<EOF
[Unit]
Description=Failure Reporter for %i
After=network-online.target

[Service]
Type=oneshot
ExecStart=${INSTALL_DIR}/failure_reporter "%i"
EOF

#* ------------------------------------------------------------------------- *#
#* 8. Install the arbiter processes as systemd services.                     *#
#* ------------------------------------------------------------------------- *#
#* Read the configurable mailer/metric interval from the config (minutes).    *#
INTERVAL_MIN=$(grep -m1 '^interval_min=' config.toml | cut -d= -f2)
INTERVAL_MIN=${INTERVAL_MIN:-5}

#* connector: stays active at all times.                                      *#
cat > /etc/systemd/system/connector.service <<EOF
[Unit]
Description=Varden connector (client connection)
After=network-online.target network.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=/root
ExecStart=${INSTALL_DIR}/connector
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

#* arbiter_updater: one-shot run daily at 03:00 via its timer.                *#
cat > /etc/systemd/system/arbiter_updater.service <<EOF
[Unit]
Description=Varden arbiter updater (one-shot)

[Service]
Type=oneshot
User=root
WorkingDirectory=/root
ExecStart=${INSTALL_DIR}/arbiter_updater
EOF

cat > /etc/systemd/system/arbiter_updater.timer <<EOF
[Unit]
Description=Run the arbiter updater daily at 03:00

[Timer]
OnCalendar=*-*-* 03:00:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

#* mailer: one-shot run every n minutes via its timer.                        *#
cat > /etc/systemd/system/mailer.service <<EOF
[Unit]
Description=Varden mailer (notification flusher)

[Service]
Type=oneshot
User=root
WorkingDirectory=/root
ExecStart=${INSTALL_DIR}/mailer
EOF

cat > /etc/systemd/system/mailer.timer <<EOF
[Unit]
Description=Run the mailer every ${INTERVAL_MIN} minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=${INTERVAL_MIN}min
AccuracySec=1min

[Install]
WantedBy=timers.target
EOF

#* metric: one-shot run every n minutes via its timer.                        *#
cat > /etc/systemd/system/metric.service <<EOF
[Unit]
Description=Varden metric collector

[Service]
Type=oneshot
User=root
WorkingDirectory=/root
ExecStart=${INSTALL_DIR}/metric
EOF

cat > /etc/systemd/system/metric.timer <<EOF
[Unit]
Description=Run the metric collector every ${INTERVAL_MIN} minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=${INTERVAL_MIN}min
AccuracySec=1min

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload

#* Start connector immediately and arm all timers.                            *#
systemctl enable --now connector.service || true
systemctl enable --now arbiter_updater.timer || true
systemctl enable --now mailer.timer || true
systemctl enable --now metric.timer || true

#* ------------------------------------------------------------------------- *#
#* 9. Let the operator choose optional components (GUI when possible).        *#
#* ------------------------------------------------------------------------- *#
if ! command -v whiptail &>/dev/null; then
    echo "'whiptail' is not installed, installing..."
    case "$HOST_ID_LIKE" in
        *debian*) install_pkg "$HOST_ID_LIKE" whiptail ;;
        *fedora*) install_pkg "$HOST_ID_LIKE" newt ;;
    esac
fi

CHOICES=$(whiptail --title "Setup config" --checklist \
"Select components for installation (Space - select, Enter - confirm):" 20 70 8 \
"ssh" "Fail2ban + change ssh port 22 -> 2222" ON \
"security" "Automatic security updates" ON \
"nginx" "Nginx" OFF \
"firewall" "UFW firewall" ON \
"ssl" "Lets Encrypt certificates" OFF \
"failure-reporter" "Enable failure reporter service" ON 3>&1 1>&2 2>&3) || true

#* Notify the operator when they cancel or pick nothing.
if [[ -z "${CHOICES// /}" ]]; then
    echo "No components selected; skipping optional setup."
fi

declare -A OPTS=( [ssh]=False [security]=False [nginx]=False [firewall]=False [ssl]=False [failure-reporter]=False )

#* ------------------------------------------------------------------------- *#
#* 10. Apply each selected component.                                         *#
#* ------------------------------------------------------------------------- *#
for item in $CHOICES; do
    name="${item//\"/}"
    case "$name" in
        ssh)             setup_ssh "$HOST_ID_LIKE";            OPTS[ssh]=True ;;
        security)        setup_security "$HOST_ID_LIKE";       OPTS[security]=True ;;
        nginx)           setup_nginx "$HOST_ID_LIKE";          OPTS[nginx]=True ;;
        firewall)        setup_firewall "$HOST_ID_LIKE";       OPTS[firewall]=True ;;
        ssl)             setup_ssl "$HOST_ID_LIKE";            OPTS[ssl]=True ;;
        failure-reporter)
            setup_failure_reporter
            systemctl enable --now failure_reporter@.service || true
            OPTS[failure-reporter]=True ;;
    esac
done

#* Record which components were enabled for later reference.
for key in "${!OPTS[@]}"; do
    echo "${key}=${OPTS[$key]}" >> config.toml
done

#* ------------------------------------------------------------------------- *#
#* 11. Create the worker user that owns user-facing services.                 *#
#* ------------------------------------------------------------------------- *#
#* Run as a subprocess so its set -e / exit do not abort this script.
bash "${BIN_DIR}/user.sh"

#* ------------------------------------------------------------------------- *#
#* 12. Move config + queue into the running user's .config and reload.        *#
#* ------------------------------------------------------------------------- *#
CONFIG_FOLDER_PATH="${HOME}/.config/varden/"
mkdir -p "${CONFIG_FOLDER_PATH}"
mv -f config.toml "${CONFIG_FOLDER_PATH}"

#* The arbiter processes were already enabled above - just make sure they are up.
#*
#* The connector exits non-zero rather than listening without an allowlist, so
#* make sure the directory it reads exists; the operator drops client public
#* keys into allowed_keys afterwards. Without this a fresh install would
#* restart-loop until they did.
mkdir -p /root/.connector
touch /root/.connector/allowed_keys
systemctl restart connector.service || true

echo
echo "Arbiter installed at ${INSTALL_DIR} (root-protected)."
echo "Services running as root: connector.service (always),"
echo "  arbiter_updater.timer (03:00 daily), mailer.timer and"
echo "  metric.timer (every ${INTERVAL_MIN} minutes)."
echo "User-facing services should be created under the '${WORKER_USER}' user."
echo "All done."