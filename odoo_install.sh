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
#      Python than the system one (Odoo < 15)
#
# Everything else uses the defaults below.
# =============================================================================

INVOKING_USER=$(whoami)

# Defaults
OE_PASSWORD="admin"
OE_PORT="8069"

# Python version required by Odoo < 15
OLD_PY_VERSION="3.6"

# Set during execution
OE_USER="$INVOKING_USER"
OE_HOME="/home/$INVOKING_USER"
CREATE_USER="no"
PYTHON_MANAGER="uv"
VENV_DIR=""
START_PYTHON="python3"

# =============================================================================
# Helper Functions
# =============================================================================

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Runs a command as the Odoo user. Falls back to a plain shell when the Odoo
# user is the one running the script.
run_as_oe() {
    if [ "$OE_USER" = "$INVOKING_USER" ]; then
        bash -c "$1"
    else
        sudo -u "$OE_USER" -H bash -c "$1"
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
    local choice
    choice=$(whiptail --title "Installation User" --menu \
"Which user should own the Odoo installation?" 15 70 2 \
"current" "Use the current user ($INVOKING_USER)" \
"new" "Create a new user" \
3>&1 1>&2 2>&3) || exit 1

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

select_python_manager() {
    # Only asked when a different Python version is needed (Odoo < 15).
    [ "$version" -lt 15 ] || return 0

    PYTHON_MANAGER=$(whiptail --title "Python Version Manager" --menu \
"Odoo $version needs Python $OLD_PY_VERSION, not the system Python.

How should it be installed?" 16 70 2 \
"pyenv" "Build Python $OLD_PY_VERSION from source" \
"uv" "Fetch Python $OLD_PY_VERSION with uv (needs uv support)" \
3>&1 1>&2 2>&3) || exit 1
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
        run_as_oe "$UV_BIN venv --python $py_version $VENV_DIR" || {
            echo "Error: uv could not provide Python $py_version."
            echo "Re-run the script and choose pyenv instead."
            exit 1
        }
    else
        run_as_oe "$UV_BIN venv $VENV_DIR" || {
            echo "Error: failed to create virtual environment."
            exit 1
        }
    fi

    START_PYTHON="$VENV_DIR/bin/python"
    echo "Virtual environment created: $VENV_DIR"
}

setup_pyenv() {
    echo -e "\n---- Installing Python $OLD_PY_VERSION via pyenv ----"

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
    run_as_oe "PYENV_ROOT=$pyenv_root $pyenv_bin install -s $OLD_PY_VERSION"
    run_as_oe "cd $OE_HOME_EXT && PYENV_ROOT=$pyenv_root $pyenv_bin local $OLD_PY_VERSION"

    # Resolve the exact version that got installed (e.g. 3.6 -> 3.6.15)
    local resolved
    resolved=$(run_as_oe "PYENV_ROOT=$pyenv_root $pyenv_bin versions --bare | grep '^${OLD_PY_VERSION}' | tail -1")

    if [ -z "$resolved" ]; then
        echo "Error: Python $OLD_PY_VERSION was not installed by pyenv."
        exit 1
    fi

    START_PYTHON="$pyenv_root/versions/$resolved/bin/python"
    echo "Python $resolved ready at $START_PYTHON"
}

setup_python_env() {
    if [ "$version" -lt 15 ]; then
        if [ "$PYTHON_MANAGER" = "pyenv" ]; then
            setup_pyenv
        else
            create_uv_venv "$OLD_PY_VERSION"
        fi
    else
        # System Python is fine - just create a venv with uv
        create_uv_venv ""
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
        run_as_oe "$UV_BIN pip install --python $VENV_DIR/bin/python -r $requirements_file" || {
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

    detect_wkhtmltopdf_package() {
        if [ -f /etc/os-release ]; then
            . /etc/os-release
            case "$VERSION_CODENAME" in
                jammy|kinetic|lunar|mantic|noble) echo "odoo-wkhtmltopdf-ubuntu-jammy-x86_64-0.13.0-nightly.deb" ;;
                focal) echo "odoo-wkhtmltopdf-ubuntu-focal-x86_64-0.13.0-nightly.deb" ;;
                *) echo "odoo-wkhtmltopdf-ubuntu-jammy-x86_64-0.13.0-nightly.deb" ;;
            esac
        else
            echo "odoo-wkhtmltopdf-ubuntu-jammy-x86_64-0.13.0-nightly.deb"
        fi
    }

    local pkg
    pkg=$(detect_wkhtmltopdf_package)
    local url="https://github.com/odoo/wkhtmltopdf/releases/download/nightly/$pkg"
    local tmp_pkg="/tmp/$pkg"

    if wget -q "$url" -O "$tmp_pkg"; then
        sudo dpkg -i "$tmp_pkg" || sudo apt-get install -f -y
        rm -f "$tmp_pkg"
    else
        echo "Warning: Failed to download wkhtmltopdf."
    fi
}

install_odoo() {
    echo -e "\n---- Starting Installation ----"

    # Update Server
    echo -e "\n---- Update Server ----"
    sudo apt install -y libpq-dev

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

    install_wkhtmltopdf

    # Clone Odoo
    echo -e "\n==== Installing ODOO Server ===="
    run_as_oe "cd $OE_HOME_EXT && git clone --depth 1 --branch $f_version https://www.github.com/odoo/odoo" || {
        echo "Error: Failed to clone Odoo."
        exit 1
    }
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
    echo ""
    echo "Commands:"
    if [ "$OE_USER" != "$INVOKING_USER" ]; then
        echo "  Shell:    sudo -u $OE_USER -H bash"
        echo ""
    fi
    echo "  Start:    cd $OE_HOME_EXT/odoo && $START_PYTHON odoo-bin \\"
    echo "              --http-port=$OE_PORT \\"
    echo "              --addons-path=$OE_HOME_EXT/odoo/addons,$CUSTOM"
    echo "  Stop:     pkill -f odoo-bin"
    if [ -n "$VENV_DIR" ]; then
        echo ""
        echo "  Activate: source $VENV_DIR/bin/activate"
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
    select_python_manager
    create_odoo_user
    setup_directories
    install_odoo
    show_completion
}

# Run main function
main "$@"
