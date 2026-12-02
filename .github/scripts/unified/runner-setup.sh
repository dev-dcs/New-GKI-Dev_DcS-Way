#!/usr/bin/env bash
set -eo pipefail

for junk in /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache/CodeQL; do
  sudo rm -rf "$junk" &
done
sudo docker image prune --all --force >/dev/null 2>&1 &
wait
df -h

sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  bc bison build-essential ccache curl flex git git-lfs gnupg gperf \
  libdw-dev libelf-dev libncurses5-dev libssl-dev libxml2-utils lz4 pahole \
  python3 python3-pip rsync unzip wget xz-utils zip zstd \
  gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu
mkdir -p ~/bin
curl -fsSL --retry 3 https://storage.googleapis.com/git-repo-downloads/repo > ~/bin/repo
chmod a+x ~/bin/repo
echo "$HOME/bin" >> "$GITHUB_PATH"
