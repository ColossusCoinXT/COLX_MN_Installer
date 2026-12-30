# ColossusXT Masternode Installer

Shell script to install a [COLX Masternode](https://colossusxt.io/) on a modern Linux server. Use it at your own risk.

The script installs the official prebuilt release from GitHub (no compiling, no third-party PPAs, no system-wide upgrade) and runs the daemon as a hardened systemd service under a dedicated unprivileged user.

## Requirements

* A VPS with a public IPv4 address and TCP port **51572** reachable from the internet
* systemd
* Root access
* One of the following package managers: `apt`, `dnf`/`yum`, `pacman`, `zypper`
* CPU architecture: x86_64 (recommended), i686 or 32-bit ARM (armv6/armv7)

Tested on Ubuntu, Debian, Rocky Linux, Arch Linux and openSUSE (package and download steps). Other systemd-based distributions with one of the package managers above should work as well. 64-bit ARM (aarch64) has no published build and is not supported by the script.

## Installation

```
curl -fsSL https://raw.githubusercontent.com/ColossusCoinXT/COLX_MN_Installer/master/COLX_MN_Installer.sh -o COLX_MN_Installer.sh
sudo bash COLX_MN_Installer.sh
```

Reading the script before running it is recommended. The script asks for a masternode private key; leave it blank to have one generated.

### Options

```
--upgrade              Replace the installed binaries and restart the service
--version X.Y.Z        Install a specific release instead of the latest
--user NAME            Service user (default: colx)
--ip ADDRESS           Public IPv4 address (default: detected)
--key PRIVKEY          Masternode private key (default: generated or prompted)
--skip-firewall        Do not touch the firewall
-y, --yes              Non-interactive
```

Unattended example:

```
sudo bash COLX_MN_Installer.sh --yes --ip 203.0.113.10
```

### What the script does

* Installs only the missing basics (curl, tar, ...) with the system package manager
* Downloads the release for your CPU, prints/verifies its SHA256 and installs `colxd`, `colx-cli` and `colx-tx` to `/usr/local/bin`
* Creates the `colx` user and a private data directory (`~colx/.ColossusXT`, mode 700, config mode 600)
* Writes the config and a systemd unit `ColossusXT.service` with sandboxing options
* Opens port 51572 and keeps your SSH port reachable (detected, not assumed to be 22) using `ufw` or `firewalld`

### Upgrading

```
sudo bash COLX_MN_Installer.sh --upgrade
```

Installations made by the older script (running as root) are not changed automatically; back up your `ColossusXT.conf` and `wallet.dat` before moving to the new layout.

***

## Desktop wallet setup

After the MN is up and running, you need to configure the desktop wallet accordingly. Here are the steps for the Windows wallet:
1. Open the COLX Coin Desktop Wallet.
2. Go to RECEIVE and create a New Address: **MN1**
3. Send **10000000** **COLX** to **MN1**.
4. Wait for 6 confirmations.
5. Go to **Tools -> "Debug console - Console"**
6. Type the following command: **masternode outputs**
7. Go to **Tools -> "Open Masternode Configuration File"**
8. Add the following entry:
```
Alias Address Privkey TxHash Output_index
```
* Alias: **MN1**
* Address: **VPS_IP:PORT**
* Privkey: **Masternode Private Key**
* TxHash: **First value from Step 6**
* Output index: **Second value from Step 6**
9. Save and close the file.
10. Go to **Masternode Tab**. If the tab is not shown, enable it from: **Settings - Options - Wallet - Show Masternodes Tab**
11. Click **Update status** to see your node. If it is not shown, close the wallet and start it again. Make sure the wallet is unlocked.
12. Open **Debug Console** and type:
```
startmasternode "alias" "0" "MN1"
```
***

## Usage

Service control (as root):

```
systemctl status ColossusXT
systemctl start ColossusXT
systemctl stop ColossusXT
systemctl restart ColossusXT
journalctl -u ColossusXT -f
```

Node status (the CLI must run as the service user):

```
sudo -u colx colx-cli -datadir=/home/colx/.ColossusXT mnsync status
sudo -u colx colx-cli -datadir=/home/colx/.ColossusXT getblockchaininfo
sudo -u colx colx-cli -datadir=/home/colx/.ColossusXT masternode status
```

***
