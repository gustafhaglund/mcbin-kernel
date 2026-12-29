#!/bin/bash
set -e
set -u

# 1. File locking (Mutex) to prevent overlapping cron jobs
exec 200>/var/lock/update-kernel.lock
flock -n 200 || { echo "Script is already running. Aborting."; exit 0; }

REPO="gustafhaglund/mcbin-kernel"
WORK_DIR="/var/cache/custom-kernel"
TOKEN_FILE="/root/kernel-update/.github_token"
EMAIL="sysadmin@example.com"

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

if [ ! -f "$TOKEN_FILE" ]; then
    echo "Fatal: Token file is missing."
    exit 1
fi
GH_TOKEN=$(cat "$TOKEN_FILE")
AUTH_HEADER="Authorization: Bearer $GH_TOKEN"

# 2. Deterministic JSON parsing via jq
API_RESPONSE=$(curl -s -H "$AUTH_HEADER" "https://api.github.com/repos/$REPO/releases/latest")

# If a rate limit or token error occurs, GitHub does not return 'tag_name'
LATEST_TAG=$(echo "$API_RESPONSE" | jq -r '.tag_name // empty')
CURRENT_TAG=$(cat "$WORK_DIR/.current_tag" 2>/dev/null || echo "none")

if [ -z "$LATEST_TAG" ]; then
    # Fail loudly: an expired token must not silently stop security updates.
    echo "Fatal: No release returned by the GitHub API (expired token or rate limit?)." >&2
    exit 1
fi
if [ "$LATEST_TAG" == "$CURRENT_TAG" ]; then
  exit 0
fi

echo "New kernel $LATEST_TAG detected. Downloading..."

# 3. Clear the workspace and initiate stateless download
rm -f *.deb sha256sums.txt

ASSET_URLS=$(echo "$API_RESPONSE" | jq -r '.assets[] | select(.name | test("\\.(deb|txt)$")) | .url')

for url in $ASSET_URLS; do
    curl -s -L -J -O -H "Accept: application/octet-stream" -H "$AUTH_HEADER" "$url"
done

# 4. Cryptographic Verification
if [ ! -f "sha256sums.txt" ]; then
    echo "Fatal: sha256sums.txt is missing from the release. Cannot verify. Aborting."
    rm -f *.deb
    exit 1
fi

# Every listed file must exist and match, and no unlisted .deb may be present.
if ! sha256sum --check --strict sha256sums.txt ||
   [ "$(awk '{print $2}' sha256sums.txt | sed 's/^\*//' | sort)" != "$(printf '%s\n' *.deb | sort)" ]; then
    echo "Fatal: Checksum verification failed or the package list does not match."
    rm -f *.deb sha256sums.txt
    exit 1
fi

# 5. Ensure sufficient disk space in /boot (Heuristic: Requires >40MB free)
# 'df -k' returns space in 1K blocks. 40000 = ~40MB.
BOOT_FREE=$(df -k /boot | awk 'NR==2 {print $4}')
if [ "$BOOT_FREE" -lt 40000 ]; then
    echo "Fatal: Insufficient disk space on /boot ($BOOT_FREE KB free). Aborting."
    rm -f *.deb sha256sums.txt
    exit 1
fi

# 6. Atomic Installation
echo "Verification passed. Installing..."
# Export noninteractive to prevent dpkg from stalling on configuration prompts
export DEBIAN_FRONTEND=noninteractive
dpkg -i *.deb

# --- NOTIFICATION AND STATE ---

# Set flag for SSH login (MOTD)
touch /var/run/reboot-required

# Send asynchronous alert (requires a configured MTA, e.g., postfix or s-nail)
echo "A new Linux kernel (version $LATEST_TAG) has been installed. The machine requires a manual reboot to load the new kernel." | mail -s "[SBC] Kernel Updated: Reboot Required" $EMAIL

# 7. State Management
echo "$LATEST_TAG" > "$WORK_DIR/.current_tag"
rm -f *.deb sha256sums.txt

echo "System is updated. The new kernel (version $LATEST_TAG) will be initialized upon the next manual reboot."
