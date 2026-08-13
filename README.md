# Odoo Installation Scripts

Automated installation scripts for Odoo ERP and ZSH shell setup on Ubuntu/Debian systems.

## Scripts

### 1. `odoo_install.sh` - Odoo ERP Installer

Minimal Odoo installer. Asks for the version, then installs everything.

#### Features

- **Single Prompt** - Pick the Odoo version; nothing else is asked
- **Native Installation** - Installs Odoo directly on the system
- Supports Odoo versions 12-19

#### Prerequisites

- Ubuntu/Debian based system
- sudo privileges
- Internet connection

#### Usage

```bash
chmod +x odoo_install.sh
./odoo_install.sh
```

#### Prompt

| Screen | Options |
|--------|---------|
| Odoo Version | 12, 13, 14, 15, 16, 17, 18, 19 |

Defaults are set at the top of the script (`OE_PASSWORD`, `OE_PORT`) — edit them
there if you need different values.

#### What It Installs

- Odoo source cloned from the official repository
- PostgreSQL locally, with a superuser role for the current user
- Python dependencies via pip
- wkhtmltopdf (Odoo nightly build)

#### Generated Files

```
~/workspace/odoo{version}/odoo/            # Odoo source
~/workspace/custom_addons/odoo{version}/   # Custom addons directory
```

No `odoo.conf` is generated — run Odoo with command-line options, or create
your own config file and pass it with `-c`.

#### Commands

```bash
# Start Odoo
cd ~/workspace/odoo{version}/odoo
python3 odoo-bin --http-port=8069 \
  --addons-path=~/workspace/odoo{version}/odoo/addons,~/workspace/custom_addons/odoo{version}

# Stop Odoo
pkill -f odoo-bin
```

---

### 2. `zsh_install.sh` - ZSH + Powerlevel10k Installer

Installs a complete ZSH environment with Oh-My-Zsh, Powerlevel10k theme, and plugins.

#### Features

- Oh-My-Zsh framework
- Powerlevel10k theme
- zsh-autosuggestions plugin
- MesloLGS NF fonts

#### Usage

```bash
chmod +x zsh_install.sh
./zsh_install.sh
```

#### Post-Installation

1. Set terminal font to `MesloLGS NF`
2. Run `exec zsh` or restart terminal
3. Run `p10k configure` to customize prompt

---

## Requirements

| Package | Purpose |
|---------|---------|
| git | Repository cloning |
| curl | Downloading files |
| wget | Downloading packages |
| sudo | Administrative tasks |
| whiptail | Interactive menus (auto-installed) |

## Tested On

- Ubuntu 22.04 LTS (Jammy)
- Ubuntu 24.04 LTS (Noble)

## Troubleshooting

### Common Issues

1. **Port already in use**: Start Odoo with a different `--http-port`
2. **PostgreSQL auth failure**: The role password is `OE_PASSWORD` from the script (default `admin`)

## License

MIT License
