#!/bin/bash

set -e

# =============================================================================
# Odoo Installation Script (Versions 12-19)
# =============================================================================
# Supported: Ubuntu/Debian based systems
# The only prompt is the Odoo version. Everything else uses the defaults below.
# =============================================================================

OE_USER=$(whoami)
OE_HOME="/home/$OE_USER"

# Defaults
OE_PASSWORD="admin"
OE_PORT="8069"

# =============================================================================
# Helper Functions
# =============================================================================

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

detect_shell() {
    if [ -n "$BASH_VERSION" ]; then
        echo "bash"
    elif [ -n "$ZSH_VERSION" ]; then
        echo "zsh"
    else
        basename "$SHELL"
    fi
}

check_whiptail() {
    if ! command_exists whiptail; then
        echo "Installing whiptail for interactive menu..."
        sudo apt-get update && sudo apt-get install -y whiptail
    fi
}

# =============================================================================
# Version Selection
# =============================================================================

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

# =============================================================================
# Installation Functions
# =============================================================================

setup_directories() {
    OE_HOME_EXT="$OE_HOME/workspace/odoo${version}"
    CUSTOM="$OE_HOME/workspace/custom_addons/odoo${version}"

    sudo -u "$OE_USER" mkdir -p "$OE_HOME_EXT"
    sudo -u "$OE_USER" mkdir -p "$CUSTOM"
}

install_odoo() {
    echo -e "\n---- Starting Installation ----"

    # Update Server
    echo -e "\n---- Update Server ----"
    sudo apt install -y libpq-dev

    # Check if the version is less than 15 (requires older Python via pyenv)
    if [ "$version" -lt 15 ]; then
        echo "Version is less than 15. Proceeding with pyenv installation..."

        # Install dependencies
        echo "Installing required dependencies..."
        sudo apt install -y make build-essential libssl-dev zlib1g-dev \
            libbz2-dev libreadline-dev libsqlite3-dev wget curl llvm \
            libncurses5-dev libncursesw5-dev xz-utils tk-dev \
            libffi-dev liblzma-dev python3-pyopenssl git

        # Configure pyenv in shell files
        update_shell_config() {
            local shell_config=$1
            echo "Configuring $shell_config for pyenv..."
            if ! grep -q 'export PYENV_ROOT="$HOME/.pyenv"' "$shell_config"; then
                echo -e '\n# Pyenv configuration' >>"$shell_config"
                echo 'export PYENV_ROOT="$HOME/.pyenv"' >>"$shell_config"
                echo 'export PATH="$PYENV_ROOT/bin:$PATH"' >>"$shell_config"
                echo 'eval "$(pyenv init --path)"' >>"$shell_config"
                echo 'eval "$(pyenv init -)"' >>"$shell_config"
            fi
        }

        if command_exists pyenv; then
            echo "pyenv is already installed."
        else
            echo "Installing pyenv..."
            curl https://pyenv.run | bash
            update_shell_config ~/.bashrc

            if command_exists zsh; then
                update_shell_config ~/.zshrc
            fi

            current_shell=$(detect_shell)
            if [ "$current_shell" = "bash" ] && [ -f ~/.bashrc ]; then
                source ~/.bashrc
            elif [ "$current_shell" = "zsh" ] && [ -f ~/.zshrc ]; then
                source ~/.zshrc
            fi
        fi

        if command_exists pyenv; then
            pyenv --version
            if ! pyenv versions --bare | grep -q "^3\.6"; then
                pyenv install 3.6
            fi
            cd "$OE_HOME_EXT" || exit
            pyenv local 3.6
        else
            echo "Error: pyenv installation failed."
            exit 1
        fi
    else
        cd "$OE_HOME_EXT" || exit
    fi

    # Install PostgreSQL
    echo -e "\n---- Installing PostgreSQL ----"
    sudo apt-get install -y postgresql postgresql-server-dev-all
    sudo -u postgres createuser -s "$OE_USER" 2>/dev/null || true
    sudo -u postgres psql -c "ALTER ROLE \"$OE_USER\" WITH PASSWORD '$OE_PASSWORD';"

    # Install Dependencies
    echo -e "\n--- Installing Python 3 + pip3 --"
    sudo apt-get install -y python3 python3-pip
    sudo apt-get install -y git python3-cffi build-essential wget python3-dev python3-venv python3-wheel libxslt-dev libzip-dev libldap2-dev libsasl2-dev python3-setuptools node-less libpng-dev libjpeg-dev gdebi

    # Install Python requirements
    echo -e "\n---- Install python packages/requirements ----"
    REQUIREMENTS_URL="https://github.com/odoo/odoo/raw/$f_version/requirements.txt"

    if [ "$version" -lt 15 ]; then
        pip3 install -r "$REQUIREMENTS_URL" || { echo "Error: Failed to install Python packages."; exit 1; }
    else
        pip3 install -r "$REQUIREMENTS_URL" --break-system-packages || { echo "Error: Failed to install Python packages."; exit 1; }
    fi

    # Install Wkhtmltopdf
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

    WKHTMLTOPDF_PKG=$(detect_wkhtmltopdf_package)
    WKHTMLTOPDF_URL="https://github.com/odoo/wkhtmltopdf/releases/download/nightly/$WKHTMLTOPDF_PKG"

    if wget -q "$WKHTMLTOPDF_URL" -O "$WKHTMLTOPDF_PKG"; then
        sudo dpkg -i "$WKHTMLTOPDF_PKG" || sudo apt-get install -f -y
        rm -f "$WKHTMLTOPDF_PKG"
    else
        echo "Warning: Failed to download wkhtmltopdf."
    fi

    # Clone Odoo
    echo -e "\n==== Installing ODOO Server ===="
    cd "$OE_HOME_EXT" || exit
    git clone --depth 1 --branch "$f_version" https://www.github.com/odoo/odoo || { echo "Error: Failed to clone Odoo."; exit 1; }
}

show_completion() {
    clear
    echo ""
    echo "=============================================="
    echo "  Odoo $version Installation Complete!"
    echo "=============================================="
    echo ""
    echo "Paths:"
    echo "  - Install dir:   $OE_HOME_EXT"
    echo "  - Custom addons: $CUSTOM"
    echo ""
    echo "Commands:"
    echo "  Start:    cd $OE_HOME_EXT/odoo && python3 odoo-bin \\"
    echo "              --http-port=$OE_PORT \\"
    echo "              --addons-path=$OE_HOME_EXT/odoo/addons,$CUSTOM"
    echo "  Stop:     pkill -f odoo-bin"
    echo ""
    echo "Access Odoo at: http://localhost:$OE_PORT"
    echo ""
}

# =============================================================================
# Main Execution
# =============================================================================

main() {
    check_whiptail
    select_version
    setup_directories
    install_odoo
    show_completion
}

# Run main function
main "$@"
