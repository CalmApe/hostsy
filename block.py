#!/usr/bin/env python3
"""Block the domains listed in ./domains/*.txt via the system hosts file."""

import ctypes
import os
import platform
import re
import shutil
import subprocess
import sys
from datetime import datetime
from pathlib import Path

if sys.version_info < (3, 11):
    sys.exit("Error: Python 3.11 or newer is required (for tomllib).")
import tomllib

BASE_DIR = Path(__file__).resolve().parent
DOMAINS_DIR = BASE_DIR / "domains"
BACKUPS_DIR = BASE_DIR / "backups"
CONFIG_FILE = BASE_DIR / "config.toml"

START_MARKER = "# >>> domain-blocker start (managed, do not edit) >>>"
END_MARKER = "# <<< domain-blocker end <<<"
BLOCK_ADDRESSES = ("0.0.0.0", "::")  # IPv4 and IPv6

LABEL = r"(?!-)[a-z0-9_-]{1,63}(?<!-)"
LABEL_RE = re.compile(LABEL)
# At least one dot, and the last label starts with a letter (rejects IPs).
DOMAIN_RE = re.compile(rf"(?:{LABEL}\.)+(?=[a-z]){LABEL}")


def warn(message):
    print(f"Warning: {message}", file=sys.stderr)


def hosts_path():
    system = platform.system()
    if system == "Linux":
        return Path("/etc/hosts")
    if system == "Windows":
        root = os.environ.get("SystemRoot", r"C:\Windows")
        return Path(root) / "System32" / "drivers" / "etc" / "hosts"
    sys.exit(f"Error: unsupported operating system: {system}")


def is_admin():
    if platform.system() == "Windows":
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    return os.geteuid() == 0


def load_subdomains():
    try:
        with CONFIG_FILE.open("rb") as file:
            subdomains = tomllib.load(file)["subdomains"]
    except (OSError, KeyError, ValueError) as error:
        sys.exit(f"Error: cannot read 'subdomains' from {CONFIG_FILE}: {error!r}")
    if not isinstance(subdomains, list):
        sys.exit("Error: 'subdomains' in config.toml must be a list.")

    valid = []
    for entry in subdomains:
        name = str(entry).strip().lower()
        if all(LABEL_RE.fullmatch(part) for part in name.split(".")):
            valid.append(name)
        else:
            warn(f"config.toml: skipping invalid subdomain {entry!r}")
    return valid


def parse_domain(text):
    """Return the normalized domain, or None if the text is not a domain."""
    try:
        domain = text.rstrip(".").encode("idna").decode("ascii").lower()
    except UnicodeError:
        return None
    if len(domain) > 253 or not DOMAIN_RE.fullmatch(domain):
        return None
    if domain == "localhost.localdomain":
        return None
    return domain


def load_domains():
    files = sorted(DOMAINS_DIR.glob("*.txt"))
    if not files:
        # Stop here, otherwise a missing folder would unblock everything.
        sys.exit(f"Error: no .txt files found in {DOMAINS_DIR}")

    domains = set()
    for path in files:
        try:
            lines = path.read_text(encoding="utf-8-sig").splitlines()
        except (OSError, UnicodeError) as error:
            sys.exit(f"Error: cannot read {path}: {error}")
        for number, line in enumerate(lines, start=1):
            # '#' starts a comment at the line start or after whitespace.
            entry = re.split(r"(?:^|\s)#", line, maxsplit=1)[0].strip()
            if not entry:
                continue
            domain = parse_domain(entry)
            if domain is None:
                warn(f"{path.name}:{number}: skipping invalid line: {entry!r}")
                continue
            domains.add(domain.removeprefix("www."))
    return domains


def expand(domains, subdomains):
    hostnames = set()
    for domain in domains:
        hostnames.add(domain)
        hostnames.update(f"{sub}.{domain}" for sub in subdomains)
    return sorted(name for name in hostnames if len(name) <= 253)


def build_hosts(old_text, hostnames):
    """Replace the managed section and keep every other line unchanged."""
    newline = "\r\n" if "\r\n" in old_text else "\n"
    kept = []
    inside = False
    for line in old_text.split("\n"):
        line = line.removesuffix("\r")
        marker = line.strip().lstrip("\ufeff")
        if marker == START_MARKER and not inside:
            inside = True
        elif marker == END_MARKER and inside:
            inside = False
        elif marker in (START_MARKER, END_MARKER):
            sys.exit("Error: damaged markers in the hosts file, fix them by hand.")
        elif not inside:
            kept.append(line)
    if inside:
        sys.exit("Error: end marker missing in the hosts file, fix it by hand.")

    while kept and not kept[-1].strip():
        kept.pop()

    if hostnames:
        if kept:
            kept.append("")
        kept.append(START_MARKER)
        kept.extend(f"{ip} {name}" for name in hostnames for ip in BLOCK_ADDRESSES)
        kept.append(END_MARKER)
    return newline.join(kept) + newline


def backup(content):
    BACKUPS_DIR.mkdir(exist_ok=True)
    stamp = datetime.now().strftime("%Y-%m-%d_%H-%M-%S-%f")
    target = BACKUPS_DIR / f"hosts_{stamp}.bak"
    with target.open("xb") as file:  # never overwrite an older backup
        file.write(content)
    return target


def flush_dns():
    if platform.system() == "Windows":
        commands = [["ipconfig", "/flushdns"]]
    else:
        commands = [["resolvectl", "flush-caches"], ["nscd", "-i", "hosts"]]

    flushed = False
    for command in commands:
        if shutil.which(command[0]):
            result = subprocess.run(command, capture_output=True)
            flushed = flushed or result.returncode == 0
    print("DNS cache flushed. Restart your browser to clear its own cache."
          if flushed else
          "Could not flush a DNS cache. Restart your browser or computer.")


def main():
    path = hosts_path()
    if not is_admin():
        sys.exit("Error: run this script with sudo / as Administrator.")

    domains = load_domains()
    hostnames = expand(domains, load_subdomains())

    try:
        old_bytes = path.read_bytes()
        # surrogateescape keeps non-UTF-8 bytes in existing lines intact
        old_text = old_bytes.decode("utf-8", "surrogateescape")
        new_bytes = build_hosts(old_text, hostnames).encode("utf-8", "surrogateescape")

        if new_bytes == old_bytes:
            print("Hosts file is already up to date.")
        else:
            print(f"Backup: {backup(old_bytes)}")
            # Written in place to keep owner, permissions and security labels.
            path.write_bytes(new_bytes)
            print(f"Blocked {len(domains)} domains ({len(hostnames)} hostnames).")
    except OSError as error:
        sys.exit(f"Error: {error}")

    flush_dns()


if __name__ == "__main__":
    main()
