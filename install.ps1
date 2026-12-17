# Install the latest neo-zig for the current user (no admin rights needed).
#   PowerShell: irm https://raw.githubusercontent.com/igor-borovoi/neo/main/install.ps1 | iex
#   cmd:        powershell -c "irm https://raw.githubusercontent.com/igor-borovoi/neo/main/install.ps1 | iex"
# Set INSTALL_DIR to choose another folder.
#
# Under iex this runs in the caller's session: the block keeps variables and
# preferences from leaking, and "exit" must not be used as it closes the shell.
& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue' # the progress bar slows PowerShell 5.1 downloads

  $cpu = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
  $arch = switch ($cpu) {
    'AMD64' { 'x86_64' }
    'ARM64' { 'aarch64' }
    default { throw "Unsupported architecture: $cpu" }
  }

  $dir = if ($env:INSTALL_DIR) { $env:INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\neo-zig' }
  New-Item -ItemType Directory -Force $dir | Out-Null
  $exe = Join-Path $dir 'neo-zig.exe'

  Write-Host "Downloading neo-zig for windows-$arch..."
  Invoke-WebRequest -UseBasicParsing -OutFile $exe "https://github.com/igor-borovoi/neo/releases/latest/download/neo-zig-windows-$arch.exe"
  Write-Host "Installed: $exe"

  if (($env:Path -split ';').TrimEnd('\') -notcontains $dir.TrimEnd('\')) {
    Write-Host ""
    Write-Host "Note: $dir is not in your PATH."
    Write-Host "Add it under 'Edit environment variables for your account' in the Start menu,"
    Write-Host "then open a new terminal and run: neo-zig"
  }
}
