# Hosts Blocker

A small Python script that blocks distracting websites and image or video hosts on Windows and Linux. It reads domain lists from plain text files and writes them into the system hosts file, so the same setup works on every device.

**Motivation:** Editing the hosts file by hand is tedious, and keeping it identical on every machine is error-prone. This project keeps the lists in simple text files that you can edit at any time.

## Usage

1. Put your lists in `domains/*.txt`, one domain per line. Lines starting with `#` are comments.
2. Edit `config.toml` to choose which subdomain prefixes are added automatically.
3. Run the script as administrator:
   - Linux: `sudo python3 block.py`
   - Windows: run `py block.py` in a terminal opened as Administrator

Each run backs up the current hosts file to `backup/` before changing it.

## Requirements

Python 3.11 or newer. No other packages.

## Disclaimer

Use at your own risk. This project changes a system file, and it may break websites, apps, games, or other software. **You are solely responsible for anything that breaks.** Keep the backups in `backup/`, and restore from them if needed.
