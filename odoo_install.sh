#!/bin/bash

set -e

# =============================================================================
# Odoo Installation Script (Versions 12-19)
# =============================================================================
# Supported: Ubuntu/Debian based systems
#
# Prompts:
#   1. Installation user (current user or a newly created one)
#   2. Odoo version
#   3. Python manager (pyenv or uv) - only when the version needs an older
#      Python than the system one (Odoo 12-16)
#
# An odoo.conf and a systemd service are generated automatically, so Odoo
# starts on boot and its settings live in one editable file.
# Everything else uses the defaults below.
# =============================================================================

# Who the script is really running as, and who is asking for the install. They
# differ under sudo: the shell is root, but the person is $SUDO_USER, and
# "install for the current user" should mean them - not root.
ACTUAL_USER=$(id -un)
INVOKING_USER="$ACTUAL_USER"
if [ "$ACTUAL_USER" = "root" ] && [ -n "$SUDO_USER" ] && [ "$SUDO_USER" != "root" ]; then
    INVOKING_USER="$SUDO_USER"
fi

# Defaults
OE_PORT="8069"

# Password for the PostgreSQL role. Unused day to day - Odoo reaches the
# database over the local socket with peer authentication - but it matters if
# you ever switch to a TCP connection, so it is generated rather than fixed.
OE_PASSWORD=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)

# Python version each Odoo release needs. Empty means the system Python is fine.
PY_FOR_12_14="3.6"
PY_FOR_15="3.9"
PY_FOR_16="3.10"

# Set during execution
OE_USER="$INVOKING_USER"
OE_HOME="/home/$INVOKING_USER"
CREATE_USER="no"
PYTHON_MANAGER="uv"
REQUIRED_PY=""
VENV_DIR=""
START_PYTHON="python3"
SERVICE_NAME=""
OE_CONFIG_FILE=""
OE_MASTER_PW=""

# =============================================================================
# Helper Functions
# =============================================================================

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Runs a command as the Odoo user. Falls back to a plain shell when the Odoo
# user is the one running the script.
#
# Always starts in the Odoo user's home: the directory the script was launched
# from is often unreadable to that user (home directories are mode 750 on
# Ubuntu), and tools that search upwards from the working directory - uv looking
# for uv.toml, git looking for a repository - fail with a permission error
# rather than simply finding nothing.
run_as_oe() {
    # Compared against the real shell user, not $INVOKING_USER: under sudo the
    # shell is root, so the work still has to be handed to the Odoo user or
    # every file it creates would end up owned by root.
    if [ "$OE_USER" = "$ACTUAL_USER" ]; then
        bash -c "cd '$OE_HOME' && $1"
    else
        sudo -u "$OE_USER" -H bash -c "cd '$OE_HOME' && $1"
    fi
}

user_home() {
    getent passwd "$1" | cut -d: -f6
}

check_whiptail() {
    if ! command_exists whiptail; then
        echo "Installing whiptail for interactive menu..."
        sudo apt-get update && sudo apt-get install -y whiptail
    fi
}

# =============================================================================
# Prompts
# =============================================================================

select_user() {
    local choice="new"

    # Odoo must not run as root, and installing into /root is not what anyone
    # wants, so a real root login only gets the new-user path. Running through
    # sudo is fine: $INVOKING_USER is the person behind it, not root.
    if [ "$INVOKING_USER" = "root" ]; then
        whiptail --title "Installation User" --msgbox \
"This script is running as root.

Odoo should not run as root, so a dedicated user will be created for it." 12 70
    else
        choice=$(whiptail --title "Installation User" --menu \
"Which user should own the Odoo installation?" 15 70 2 \
"current" "Use the current user ($INVOKING_USER)" \
"new" "Create a new user" \
3>&1 1>&2 2>&3) || exit 1
    fi

    if [ "$choice" = "current" ]; then
        OE_USER="$INVOKING_USER"
        OE_HOME=$(user_home "$OE_USER")
        return 0
    fi

    while true; do
        OE_USER=$(whiptail --title "New User" --inputbox \
"Enter the username to create:" 10 60 "odoo" \
3>&1 1>&2 2>&3) || exit 1

        if ! echo "$OE_USER" | grep -Eq '^[a-z_][a-z0-9_-]*$'; then
            whiptail --title "Invalid Username" --msgbox \
"'$OE_USER' is not a valid username.

Use lowercase letters, digits, underscores and hyphens, starting with a letter or underscore." 12 60
            continue
        fi

        if id "$OE_USER" >/dev/null 2>&1; then
            if whiptail --title "User Exists" --yesno \
"User '$OE_USER' already exists.

Install Odoo under this existing user?" 12 60; then
                OE_HOME=$(user_home "$OE_USER")
                CREATE_USER="no"
                return 0
            fi
            continue
        fi

        OE_HOME="/home/$OE_USER"
        CREATE_USER="yes"
        return 0
    done
}

select_version() {
    version=$(whiptail --title "Odoo Version" --menu \
"Select Odoo version to install:" 20 60 8 \
"19" "Odoo 19 (Latest)" \
"18" "Odoo 18" \
"17" "Odoo 17" \
"16" "Odoo 16 (LTS)" \
"15" "Odoo 15" \
"14" "Odoo 14" \
"13" "Odoo 13" \
"12" "Odoo 12" \
3>&1 1>&2 2>&3) || exit 1

    f_version="${version}.0"
}

# Decides whether this Odoo release can run on the system Python.
resolve_required_python() {
    case "$version" in
        12|13|14) REQUIRED_PY="$PY_FOR_12_14" ;;
        15)       REQUIRED_PY="$PY_FOR_15" ;;
        16)       REQUIRED_PY="$PY_FOR_16" ;;
        *)        REQUIRED_PY="" ;;
    esac
}

select_python_manager() {
    # Only asked when a different Python version is needed.
    [ -n "$REQUIRED_PY" ] || return 0

    local prompt="Odoo $version needs Python $REQUIRED_PY, not the system Python.

How should it be installed?"

    if [ "$version" -lt 15 ]; then
        # uv cannot fetch Python 3.6 - it only ships builds from 3.8 up
        prompt="$prompt

Note: uv only works here if Python $REQUIRED_PY is already on this machine."
        PYTHON_MANAGER=$(whiptail --title "Python Version Manager" --menu "$prompt" 18 70 2 \
"pyenv" "Build Python $REQUIRED_PY from source (recommended)" \
"uv" "Use an existing Python $REQUIRED_PY via uv" \
3>&1 1>&2 2>&3) || exit 1
    else
        PYTHON_MANAGER=$(whiptail --title "Python Version Manager" --menu "$prompt" 16 70 2 \
"uv" "Fetch Python $REQUIRED_PY with uv (recommended)" \
"pyenv" "Build Python $REQUIRED_PY from source" \
3>&1 1>&2 2>&3) || exit 1
    fi
}

# =============================================================================
# User Setup
# =============================================================================

create_odoo_user() {
    [ "$CREATE_USER" = "yes" ] || return 0

    echo -e "\n---- Creating user $OE_USER ----"
    sudo adduser --system --quiet --shell=/bin/bash --home="$OE_HOME" \
        --gecos "Odoo" --group "$OE_USER"

    sudo mkdir -p "$OE_HOME"
    sudo chown "$OE_USER":"$OE_USER" "$OE_HOME"
    sudo chmod 755 "$OE_HOME"

    OE_HOME=$(user_home "$OE_USER")
    echo "User created: $OE_USER (home: $OE_HOME)"
}

# =============================================================================
# Python Environment
# =============================================================================

install_uv() {
    UV_BIN="$OE_HOME/.local/bin/uv"

    if [ -x "$UV_BIN" ]; then
        echo "uv is already installed."
    elif run_as_oe "command -v uv >/dev/null 2>&1"; then
        UV_BIN=$(run_as_oe "command -v uv")
        echo "uv is already installed."
    else
        echo "Installing uv for $OE_USER..."
        run_as_oe "curl -LsSf https://astral.sh/uv/install.sh | sh"
    fi

    if ! run_as_oe "$UV_BIN --version"; then
        echo "Error: uv installation failed."
        exit 1
    fi
}

# Creates the virtualenv at $VENV_DIR. Optional arg: Python version to use.
create_uv_venv() {
    local py_version=$1

    install_uv
    VENV_DIR="$OE_HOME_EXT/venv"

    echo -e "\n---- Creating virtual environment with uv ----"
    if [ -n "$py_version" ]; then
        run_as_oe "$UV_BIN venv --no-config --python $py_version $VENV_DIR" || {
            echo "Error: uv could not provide Python $py_version."
            echo "Re-run the script and choose pyenv instead."
            exit 1
        }
    else
        run_as_oe "$UV_BIN venv --no-config $VENV_DIR" || {
            echo "Error: failed to create virtual environment."
            exit 1
        }
    fi

    START_PYTHON="$VENV_DIR/bin/python"
    echo "Virtual environment created: $VENV_DIR"
}

setup_pyenv() {
    local py_version=$1

    echo -e "\n---- Installing Python $py_version via pyenv ----"

    # Build dependencies
    sudo apt install -y make build-essential libssl-dev zlib1g-dev \
        libbz2-dev libreadline-dev libsqlite3-dev wget curl llvm \
        libncurses5-dev libncursesw5-dev xz-utils tk-dev \
        libffi-dev liblzma-dev python3-pyopenssl git

    local pyenv_root="$OE_HOME/.pyenv"
    local pyenv_bin="$pyenv_root/bin/pyenv"

    # Adds the pyenv setup to a shell config file owned by the Odoo user
    update_shell_config() {
        local shell_config=$1
        [ -f "$shell_config" ] || run_as_oe "touch $shell_config"
        if ! sudo grep -q 'export PYENV_ROOT="$HOME/.pyenv"' "$shell_config" 2>/dev/null; then
            echo "Configuring $shell_config for pyenv..."
            run_as_oe "cat >> $shell_config" << 'EOF'

# Pyenv configuration
export PYENV_ROOT="$HOME/.pyenv"
export PATH="$PYENV_ROOT/bin:$PATH"
eval "$(pyenv init --path)"
eval "$(pyenv init -)"
EOF
        fi
    }

    if [ -x "$pyenv_bin" ]; then
        echo "pyenv is already installed."
    else
        echo "Installing pyenv for $OE_USER..."
        run_as_oe "curl https://pyenv.run | bash"
        update_shell_config "$OE_HOME/.bashrc"
        if command_exists zsh; then
            update_shell_config "$OE_HOME/.zshrc"
        fi
    fi

    if [ ! -x "$pyenv_bin" ]; then
        echo "Error: pyenv installation failed."
        exit 1
    fi

    run_as_oe "PYENV_ROOT=$pyenv_root $pyenv_bin --version"
    run_as_oe "PYENV_ROOT=$pyenv_root $pyenv_bin install -s $py_version"
    run_as_oe "cd $OE_HOME_EXT && PYENV_ROOT=$pyenv_root $pyenv_bin local $py_version"

    # Resolve the exact version that got installed (e.g. 3.10 -> 3.10.13)
    local resolved
    resolved=$(run_as_oe "PYENV_ROOT=$pyenv_root $pyenv_bin versions --bare | grep '^${py_version}' | tail -1")

    if [ -z "$resolved" ]; then
        echo "Error: Python $py_version was not installed by pyenv."
        exit 1
    fi

    START_PYTHON="$pyenv_root/versions/$resolved/bin/python"
    echo "Python $resolved ready at $START_PYTHON"
}

setup_python_env() {
    if [ -z "$REQUIRED_PY" ]; then
        # System Python is fine - just create a venv with uv
        create_uv_venv ""
    elif [ "$PYTHON_MANAGER" = "pyenv" ]; then
        setup_pyenv "$REQUIRED_PY"
    else
        create_uv_venv "$REQUIRED_PY"
    fi
}

install_requirements() {
    echo -e "\n---- Install python packages/requirements ----"

    local requirements_url="https://github.com/odoo/odoo/raw/$f_version/requirements.txt"
    local requirements_file
    requirements_file=$(mktemp)
    chmod 644 "$requirements_file"

    wget -q "$requirements_url" -O "$requirements_file" || {
        echo "Error: Failed to download requirements.txt for Odoo $f_version."
        rm -f "$requirements_file"
        exit 1
    }

    if [ -n "$VENV_DIR" ]; then
        run_as_oe "$UV_BIN pip install --no-config --python $VENV_DIR/bin/python -r $requirements_file" || {
            echo "Error: Failed to install Python packages."
            rm -f "$requirements_file"
            exit 1
        }
    else
        # pyenv path - packages go into the pyenv-managed Python
        run_as_oe "$START_PYTHON -m pip install -r $requirements_file" || {
            echo "Error: Failed to install Python packages."
            rm -f "$requirements_file"
            exit 1
        }
    fi

    rm -f "$requirements_file"
}

# =============================================================================
# Installation Functions
# =============================================================================

setup_directories() {
    OE_HOME_EXT="$OE_HOME/workspace/odoo${version}"
    CUSTOM="$OE_HOME/workspace/custom_addons/odoo${version}"

    sudo -u "$OE_USER" mkdir -p "$OE_HOME_EXT"
    sudo -u "$OE_USER" mkdir -p "$CUSTOM"
}

install_wkhtmltopdf() {
    echo -e "\n---- Installing wkhtmltopdf ----"

    # The distro package works on every architecture, so try it first
    if sudo apt-get install -y wkhtmltopdf; then
        echo "wkhtmltopdf installed from the distro repositories."
        return 0
    fi

    # Fall back to Odoo's nightly build, which is only published for x86_64
    local arch
    arch=$(dpkg --print-architecture 2>/dev/null || uname -m)

    if [ "$arch" != "amd64" ] && [ "$arch" != "x86_64" ]; then
        echo "Warning: no wkhtmltopdf package available for $arch. PDF reports will not work."
        return 0
    fi

    local codename="jammy"
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        [ "$VERSION_CODENAME" = "focal" ] && codename="focal"
    fi

    local pkg="odoo-wkhtmltopdf-ubuntu-${codename}-x86_64-0.13.0-nightly.deb"
    local url="https://github.com/odoo/wkhtmltopdf/releases/download/nightly/$pkg"
    local tmp_pkg="/tmp/$pkg"

    if wget -q "$url" -O "$tmp_pkg"; then
        sudo dpkg -i "$tmp_pkg" || sudo apt-get install -f -y
        rm -f "$tmp_pkg"
    else
        echo "Warning: Failed to download wkhtmltopdf. PDF reports will not work."
    fi
}

install_odoo() {
    echo -e "\n---- Starting Installation ----"

    # Refresh the package lists first: on a fresh server image they are often
    # empty or stale, and every apt-get install below would fail
    echo -e "\n---- Update Server ----"
    sudo apt-get update
    sudo apt-get install -y libpq-dev

    # Install PostgreSQL
    echo -e "\n---- Installing PostgreSQL ----"
    sudo apt-get install -y postgresql postgresql-server-dev-all
    sudo -u postgres createuser -s "$OE_USER" 2>/dev/null || true
    sudo -u postgres psql -c "ALTER ROLE \"$OE_USER\" WITH PASSWORD '$OE_PASSWORD';"

    # Install Dependencies
    echo -e "\n--- Installing Python 3 + pip3 --"
    sudo apt-get install -y python3 python3-pip
    sudo apt-get install -y git python3-cffi build-essential wget python3-dev python3-venv python3-wheel libxslt-dev libzip-dev libldap2-dev libsasl2-dev python3-setuptools node-less libpng-dev libjpeg-dev gdebi

    # Set up the Python environment (pyenv or uv venv)
    setup_python_env

    # Install Python requirements
    install_requirements

    # rtlcss is needed for right-to-left language support
    echo -e "\n---- Installing nodeJS, npm and rtlcss ----"
    sudo apt-get install -y nodejs npm
    sudo npm install -g rtlcss || echo "Warning: rtlcss install failed. RTL languages will not render correctly."

    install_wkhtmltopdf

    # Clone Odoo. Skipped when the source is already there, so the script can be
    # re-run after a failure without dying on "destination path already exists".
    echo -e "\n==== Installing ODOO Server ===="
    if run_as_oe "test -d $OE_HOME_EXT/odoo/.git"; then
        echo "Odoo source already present at $OE_HOME_EXT/odoo, skipping clone."
    else
        run_as_oe "cd $OE_HOME_EXT && git clone --depth 1 --branch $f_version https://github.com/odoo/odoo" || {
            echo "Error: Failed to clone Odoo."
            exit 1
        }
    fi

    generate_odoo_config
    install_systemd_service
}

generate_odoo_config() {
    OE_CONFIG_FILE="$OE_HOME_EXT/odoo.conf"

    if run_as_oe "test -f $OE_CONFIG_FILE"; then
        echo -e "\n---- Keeping the existing $OE_CONFIG_FILE ----"
        return 0
    fi

    echo -e "\n---- Generating $OE_CONFIG_FILE ----"

    # Alphanumeric only: '%' has a special meaning to Odoo's config parser
    OE_MASTER_PW=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)

    run_as_oe "cat > $OE_CONFIG_FILE" << EOF
[options]
; ---------------------------------------------------------------------------
; Odoo ${version}
; Edit this file, then: sudo systemctl restart odoo${version}
; ---------------------------------------------------------------------------

; Master password - required to create, duplicate or drop databases
admin_passwd = ${OE_MASTER_PW}

; Where Odoo looks for modules. Add your own paths here, comma separated.
addons_path = ${OE_HOME_EXT}/odoo/addons,${CUSTOM}

; Filestore and sessions
data_dir = ${OE_HOME}/.local/share/Odoo

; Database. Left unset, Odoo uses the local socket as the '${OE_USER}' role,
; so no password is needed. Uncomment these only for a remote database.
; db_host = 127.0.0.1
; db_port = 5432
; db_user = ${OE_USER}
; db_password = ${OE_PASSWORD}
db_name = False
db_filter = .*

; Web server
http_port = ${OE_PORT}
http_interface = 0.0.0.0
; Set to True when running behind nginx or another reverse proxy
proxy_mode = False

; Set to False once your database exists, to hide the database manager
list_db = True

; Performance. workers = 0 runs a single process; on a multi-core server try
; (cores * 2) + 1.
workers = 0
max_cron_threads = 2
limit_time_cpu = 600
limit_time_real = 1200

; Logging goes to the systemd journal: sudo journalctl -u odoo${version} -f
log_level = info
EOF

    run_as_oe "chmod 640 $OE_CONFIG_FILE"
    echo "Configuration file created."
}

install_systemd_service() {
    SERVICE_NAME="odoo${version}"

    echo -e "\n---- Installing systemd service ----"

    local oe_group
    oe_group=$(id -gn "$OE_USER")

    sudo tee "/etc/systemd/system/${SERVICE_NAME}.service" > /dev/null << EOF
[Unit]
Description=Odoo ${version}
Requires=postgresql.service
After=network.target postgresql.service

[Service]
Type=simple
User=${OE_USER}
Group=${oe_group}
WorkingDirectory=${OE_HOME_EXT}/odoo
ExecStart=${START_PYTHON} ${OE_HOME_EXT}/odoo/odoo-bin -c ${OE_CONFIG_FILE}
KillMode=mixed
Restart=on-failure
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

    sudo systemctl daemon-reload
    sudo systemctl enable "$SERVICE_NAME"

    if sudo systemctl start "$SERVICE_NAME"; then
        echo "Service ${SERVICE_NAME} started and enabled on boot."
    else
        echo "Warning: ${SERVICE_NAME} failed to start."
        echo "Check the logs with: sudo journalctl -u ${SERVICE_NAME} -n 50"
    fi
}

show_completion() {
    clear
    echo ""
    echo "=============================================="
    echo "  Odoo $version Installation Complete!"
    echo "=============================================="
    echo ""
    echo "User:            $OE_USER"
    echo ""
    echo "Paths:"
    echo "  - Install dir:   $OE_HOME_EXT"
    echo "  - Custom addons: $CUSTOM"
    if [ -n "$VENV_DIR" ]; then
        echo "  - Virtualenv:    $VENV_DIR"
    else
        echo "  - Python:        $START_PYTHON"
    fi
    echo "  - Config file:   $OE_CONFIG_FILE"
    echo "  - Service:       /etc/systemd/system/${SERVICE_NAME}.service"
    echo ""
    if [ -n "$OE_MASTER_PW" ]; then
        echo "MASTER PASSWORD: $OE_MASTER_PW"
        echo "  Needed to create or drop databases. Save it - it is also in the"
        echo "  config file as admin_passwd."
        echo ""
    fi
    echo "To change ports, addons paths or database settings, edit"
    echo "$OE_CONFIG_FILE and then restart the service."
    echo ""
    echo "Service commands:"
    echo "  Status:   sudo systemctl status $SERVICE_NAME"
    echo "  Start:    sudo systemctl start $SERVICE_NAME"
    echo "  Stop:     sudo systemctl stop $SERVICE_NAME"
    echo "  Restart:  sudo systemctl restart $SERVICE_NAME"
    echo "  Logs:     sudo journalctl -u $SERVICE_NAME -f"
    echo "  Disable:  sudo systemctl disable --now $SERVICE_NAME"
    echo ""
    echo "Run in the foreground instead:"
    echo "  sudo systemctl stop $SERVICE_NAME"
    if [ "$OE_USER" != "$INVOKING_USER" ]; then
        echo "  sudo -u $OE_USER -H bash"
    fi
    echo "  cd $OE_HOME_EXT/odoo && $START_PYTHON odoo-bin -c $OE_CONFIG_FILE"
    if [ -n "$VENV_DIR" ]; then
        echo ""
        echo "  Activate venv: source $VENV_DIR/bin/activate"
    fi
    echo ""
    echo "Access Odoo at: http://localhost:$OE_PORT"
    echo ""
}

# =============================================================================
# Main Execution
# =============================================================================

main() {
    check_whiptail
    select_user
    select_version
    resolve_required_python
    select_python_manager
    create_odoo_user
    setup_directories
    install_odoo
    show_completion
}

# Run main function
main "$@"
