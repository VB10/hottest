# Installs hottest, the native executable from a GitHub release, to
# %USERPROFILE%\.hottest\bin, and adds that to your user PATH.
#
#   irm https://raw.githubusercontent.com/passsy/hottest/main/install.ps1 | iex
#
# Settings, as environment variables:
#   HOTTEST_VERSION        a version like 0.2.0, the latest release by default
#   HOTTEST_INSTALL        where to install, %USERPROFILE%\.hottest by default
#   HOTTEST_NO_MODIFY_PATH set to leave your PATH alone
#   HOTTEST_REPO           the GitHub repository, passsy/hottest by default
#   HOTTEST_DOWNLOAD_URL   where the release files are, instead of GitHub
#
# Running it again updates hottest.
$ErrorActionPreference = 'Stop'

$repo = if ($env:HOTTEST_REPO) { $env:HOTTEST_REPO } else { 'passsy/hottest' }
$version = if ($env:HOTTEST_VERSION) { $env:HOTTEST_VERSION } else { 'latest' }
$installDir = if ($env:HOTTEST_INSTALL) { $env:HOTTEST_INSTALL } else { Join-Path $env:USERPROFILE '.hottest' }
$binDir = Join-Path $installDir 'bin'

$arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
if ($arch -ne [System.Runtime.InteropServices.Architecture]::X64) {
  throw "hottest: no release for Windows on $arch, install with: dart pub global activate hottest"
}
$name = 'hottest-windows-x64.exe'

if ($env:HOTTEST_DOWNLOAD_URL) {
  $base = $env:HOTTEST_DOWNLOAD_URL
} elseif ($version -eq 'latest') {
  $base = "https://github.com/$repo/releases/latest/download"
} else {
  $base = "https://github.com/$repo/releases/download/v$($version.TrimStart('v'))"
}

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("hottest-" + [System.Guid]::NewGuid())
New-Item -ItemType Directory -Path $temp | Out-Null
try {
  Write-Host "Downloading hottest for windows-x64 from $base"
  $ProgressPreference = 'SilentlyContinue'
  Invoke-WebRequest -UseBasicParsing -Uri "$base/$name" -OutFile (Join-Path $temp 'hottest.exe')
  Invoke-WebRequest -UseBasicParsing -Uri "$base/SHA256SUMS" -OutFile (Join-Path $temp 'SHA256SUMS')

  $expected = Get-Content (Join-Path $temp 'SHA256SUMS') |
    ForEach-Object { $parts = $_ -split '\s+'; if ($parts[1] -eq $name -or $parts[1] -eq "*$name") { $parts[0] } } |
    Select-Object -First 1
  if (-not $expected) { throw "hottest: SHA256SUMS lists no $name" }
  $actual = (Get-FileHash -Algorithm SHA256 (Join-Path $temp 'hottest.exe')).Hash
  if ($actual -ne $expected) { throw "hottest: the download of $name does not match its checksum" }

  New-Item -ItemType Directory -Force -Path $binDir | Out-Null
  $exe = Join-Path $binDir 'hottest.exe'
  # A running hottest.exe can't be overwritten, but it can be renamed.
  if (Test-Path $exe) {
    $old = "$exe.old"
    Remove-Item -Force -ErrorAction SilentlyContinue $old
    Move-Item -Force $exe $old
  }
  Move-Item -Force (Join-Path $temp 'hottest.exe') $exe
  $installed = & $exe --version
  if ($LASTEXITCODE -ne 0) { throw "hottest: the installed $exe does not run" }
  Write-Host "Installed $installed to $exe"
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $temp
}

$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$entries = if ($userPath) { $userPath -split ';' } else { @() }
if ($entries -contains $binDir) { return }
if ($env:HOTTEST_NO_MODIFY_PATH) {
  Write-Host "Add $binDir to your PATH."
  return
}
$newPath = if ($userPath) { "$binDir;$userPath" } else { $binDir }
[Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
$env:Path = "$binDir;$env:Path"
Write-Host "Added $binDir to your user PATH, open a new terminal to use hottest."
