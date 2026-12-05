# MCBESM — Minecraft Bedrock Edition Server Manager

**MCBESM** is a modular, Bash-based CLI suite designed to deploy, manage, backup, upgrade, and orchestrate multiple Minecraft Bedrock Edition dedicated server instances on Ubuntu Linux.

---

## Features

- **Multi-Instance Orchestration**: Run multiple isolated server instances simultaneously inside detached `GNU Screen` sessions.
- **Smart Port Allocation**: Automatically finds available UDP port pairs with **+2 increment logic** (IPv4 + IPv6) and disables conflicting LAN-visibility ports (`19132`/`19133`) on secondary instances.
- **Version Management & Pinning**: Fetches the latest Linux Bedrock server via Mojang's official API, supports per-instance version overrides, global version pinning (`pin`), and non-destructive upgrades (`update`).
- **World Import & Backups**: Import `.mcworld`, `.zip`, `.rar`, or world folders (auto-unwrapping nested `level.dat` archives), plus live-safe `backup` (`save hold` / `save resume`) and `restore`.
- **Headless Configuration**: View and safely update `server.properties` from the CLI (`config`) without risking regex/delimiter corruption.
- **Environment Doctor**: Built-in `doctor` command and `install.sh` script to verify Ubuntu dependencies and symlink `mcbesm` globally.

---

## Installation (Ubuntu Linux)

### Option A: Snap (Recommended — Zero Manual Dependencies)

```bash
sudo snap install mcbesm
mcbesm doctor
```

*(Server instances, downloads, and backups are stored in `~/snap/mcbesm/common` and persist across snap upgrades.)*

### Option B: From Source (Git + `install.sh`)

#### 1. Install Dependencies

```bash
sudo apt update && sudo apt install -y screen curl unzip file tar gawk sed grep bsdextrautils
# Optional (for .rar world imports):
sudo apt install -y unrar
```

#### 2. Clone & Install

```bash
git clone https://github.com/josephvibhu/mcbesm.git
cd mcbesm
./install.sh          # Symlinks /usr/local/bin/mcbesm (or use ./install.sh --user)
mcbesm doctor         # Verify environment
```

---

## Developing on Windows (WSL2 Workflow)

`mcbesm` targets Ubuntu and wraps Linux `bedrock_server` + `GNU Screen`. If you work on Windows:

1. **Install WSL2 (Ubuntu)** in an elevated PowerShell:
   ```powershell
   wsl --install -d Ubuntu
   ```
2. **Reboot** and inside your Ubuntu terminal clone the repo inside the Linux filesystem (e.g. `~/projects/mcbesm`) so Linux file permissions and `screen` sockets behave natively.
3. **Line Endings**: `.gitattributes` enforces LF (`eol=lf`) on all shell scripts and config files so Windows edits never introduce `/bin/bash^M` errors.
4. **Live Testing**: Connect from Minecraft Bedrock on Windows directly to `localhost:<port>` while running instances inside WSL2.

---

## CLI Command Reference

### Instance & Lifecycle Management
| Command | Description |
|---|---|
| `mcbesm create <name> [port] [version]` | Deploy a new server instance (auto-allocates port pair if omitted) |
| `mcbesm start <name> [world]` | Start an instance (launches default world on first boot, or prompts/uses `[world]`) |
| `mcbesm stop <name> [--force]` | Graceful `stop` with timeout, or `--force` kill |
| `mcbesm restart <name>` | Restart an instance with its active `level-name` |
| `mcbesm console <name>` | Attach to the live `screen` console (`Ctrl+A`, `D` to detach) |
| `mcbesm delete <name> [-y\|--yes]` | Permanently delete an offline instance |

### Worlds, Config & Backups
| Command | Description |
|---|---|
| `mcbesm status` | Dashboard showing instances, active world, status, version, IP, and port |
| `mcbesm worlds <name>` | List worlds inside an instance and highlight the active world |
| `mcbesm import <name> <path> <world>` | Import `.mcworld`, `.zip`, `.rar`, or folder into `worlds/<world>` |
| `mcbesm config <name> [key] [value...]` | View all properties, inspect a key, or update a value safely |
| `mcbesm backup <name>` | Archive `worlds/` and config files to `backups/<name>/` (uses `save hold`/`resume` if live) |
| `mcbesm restore <name> <archive> [-y]` | Restore worlds and configs from a `.tar.gz` backup |

### Versions & Diagnostics
| Command | Description |
|---|---|
| `mcbesm versions` | List cached `.zip` binaries in `.cache/` and show active version pin |
| `mcbesm pin [version\|clear]` | Show, set, or clear the global version pin (`version_pin.txt`) |
| `mcbesm update <name\|all> [version]` | Upgrade server binaries while preserving `worlds/` and config files |
| `mcbesm doctor` | Check all required and optional Ubuntu dependencies |

---

## Running Tests & Linting

```bash
bash -n bin/mcbesm lib/ui.sh lib/core.sh config/mcbesm.conf install.sh tests/test_mcbesm.sh
shellcheck -x bin/mcbesm lib/ui.sh lib/core.sh config/mcbesm.conf install.sh tests/test_mcbesm.sh
bash tests/test_mcbesm.sh
```

---

## Publishing to the Snap Store

`snap/snapcraft.yaml` and `.github/workflows/snap.yml` automate Snap builds and publishing:

1. Register the snap name **`mcbesm`** at [snapcraft.io](https://snapcraft.io).
2. Generate a store upload token on an Ubuntu machine with `snapcraft`:
   ```bash
   snapcraft export-login --snaps=mcbesm --acls=package_upload,package_release -
   ```
3. Add the output as a GitHub Actions secret named **`SNAPCRAFT_STORE_CREDENTIALS`** in your repository settings.
4. Push to `main` to publish to the **`edge`** channel, or push a version tag (`git tag v1.0.0 && git push origin v1.0.0`) to publish to **`stable`**.

---

## Project Structure

```text
mcbesm/
├── bin/mcbesm                  # Main CLI entry point
├── lib/
│   ├── core.sh                 # Lifecycle, config, import, backup, update logic
│   └── ui.sh                   # Colors, tables, prompts, usage output
├── config/mcbesm.conf          # Global configuration & Snap DATA_DIR/SCREENDIR support
├── templates/server.properties # Default server.properties template
├── snap/snapcraft.yaml         # Ubuntu Snap Store package definition (core24, strict)
├── tests/test_mcbesm.sh        # Self-contained integration test suite
├── install.sh                  # Ubuntu dependency check & global symlink installer
├── .github/workflows/
│   ├── ci.yml                  # GitHub Actions (bash -n, ShellCheck, tests)
│   └── snap.yml                # GitHub Actions (Snap build & Snap Store publish)
├── .cache/                     # (Ignored) Downloaded Bedrock server zips
├── instances/                  # (Ignored) Isolated server instances & worlds
└── backups/                    # (Ignored) Compressed world/config backups
```
