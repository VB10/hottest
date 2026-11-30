#!/bin/sh
# Installs hottest, the native executable from a GitHub release, to
# ~/.hottest/bin, and adds that to the PATH of your shell.
#
#   curl -fsSL https://raw.githubusercontent.com/passsy/hottest/main/install.sh | sh
#
# Settings, as environment variables:
#   HOTTEST_VERSION        a version like 0.2.0, the latest release by default
#   HOTTEST_INSTALL        where to install, ~/.hottest by default
#   HOTTEST_NO_MODIFY_PATH set to leave your shell's startup file alone
#   HOTTEST_REPO           the GitHub repository, passsy/hottest by default
#   HOTTEST_DOWNLOAD_URL   where the release files are, instead of GitHub
#
# Running it again updates hottest.
set -eu

repo="${HOTTEST_REPO:-passsy/hottest}"
version="${HOTTEST_VERSION:-latest}"
install_dir="${HOTTEST_INSTALL:-$HOME/.hottest}"
bin_dir="$install_dir/bin"

fail() {
  echo "hottest: $*" >&2
  exit 1
}

case "$(uname -s)" in
  Darwin) os=macos ;;
  Linux) os=linux ;;
  MINGW* | MSYS* | CYGWIN*) fail "on Windows, install with install.ps1 in PowerShell, see the README" ;;
  *) fail "no release for $(uname -s), install with: dart pub global activate hottest" ;;
esac

case "$(uname -m)" in
  x86_64 | amd64) arch=x64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) fail "no release for $(uname -m), install with: dart pub global activate hottest" ;;
esac
# A shell under Rosetta reports x86_64 on an Apple silicon Mac.
if [ "$os-$arch" = macos-x64 ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then
  arch=arm64
fi
target="$os-$arch"

if [ -n "${HOTTEST_DOWNLOAD_URL:-}" ]; then
  base="$HOTTEST_DOWNLOAD_URL"
elif [ "$version" = latest ]; then
  base="https://github.com/$repo/releases/latest/download"
else
  base="https://github.com/$repo/releases/download/v${version#v}"
fi

download() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -q "$1" -O "$2"
  else
    fail "needs curl or wget to download $1"
  fi
}

temp="$(mktemp -d 2>/dev/null || mktemp -d -t hottest)"
trap 'rm -rf "$temp"' EXIT

echo "Downloading hottest for $target from $base"
download "$base/hottest-$target" "$temp/hottest" || fail "could not download $base/hottest-$target"
download "$base/SHA256SUMS" "$temp/SHA256SUMS" || fail "could not download $base/SHA256SUMS"

expected="$(awk -v name="hottest-$target" '$2 == name || $2 == "*" name { print $1 }' "$temp/SHA256SUMS")"
[ -n "$expected" ] || fail "SHA256SUMS lists no hottest-$target"
if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "$temp/hottest" | awk '{ print $1 }')"
else
  actual="$(shasum -a 256 "$temp/hottest" | awk '{ print $1 }')"
fi
[ "$expected" = "$actual" ] || fail "the download of hottest-$target does not match its checksum"

mkdir -p "$bin_dir"
chmod +x "$temp/hottest"
# A move, so a hottest that runs right now keeps its file.
mv -f "$temp/hottest" "$bin_dir/hottest"
installed="$("$bin_dir/hottest" --version)" || fail "the installed $bin_dir/hottest does not run"
echo "Installed $installed to $bin_dir/hottest"

case ":$PATH:" in
  *":$bin_dir:"*) exit 0 ;;
esac

# $HOME rather than its path, like most lines there.
case "$bin_dir" in
  "$HOME"/*) shown_dir="\$HOME${bin_dir#"$HOME"}" ;;
  *) shown_dir="$bin_dir" ;;
esac
line="export PATH=\"$shown_dir:\$PATH\""
case "${SHELL:-}" in
  */zsh) profile="${ZDOTDIR:-$HOME}/.zshrc" ;;
  */bash) if [ "$os" = macos ]; then profile="$HOME/.bash_profile"; else profile="$HOME/.bashrc"; fi ;;
  */fish)
    profile="$HOME/.config/fish/config.fish"
    line="fish_add_path \"$shown_dir\""
    ;;
  *) profile="$HOME/.profile" ;;
esac

if [ -n "${HOTTEST_NO_MODIFY_PATH:-}" ]; then
  echo "Add $bin_dir to your PATH:"
  echo "  $line"
  exit 0
fi
if [ -f "$profile" ] && grep -qF "$line" "$profile"; then
  echo "Open a new terminal to use hottest, $profile adds it to the PATH."
  exit 0
fi
mkdir -p "$(dirname "$profile")"
printf '\n# hottest\n%s\n' "$line" >>"$profile"
echo "Added $bin_dir to the PATH in $profile, open a new terminal to use hottest."
