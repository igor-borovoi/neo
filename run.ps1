# Download the latest neo-zig to a temp folder, run it, then delete it.
#   PowerShell: irm https://raw.githubusercontent.com/igor-borovoi/neo/main/run.ps1 | iex
#   cmd:        powershell -c "irm https://raw.githubusercontent.com/igor-borovoi/neo/main/run.ps1 | iex"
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

  $dir = Join-Path ([IO.Path]::GetTempPath()) ("neo-zig-" + [Guid]::NewGuid())
  New-Item -ItemType Directory $dir | Out-Null
  try {
    $exe = Join-Path $dir 'neo-zig.exe'
    Write-Host "Downloading neo-zig for windows-$arch..."
    Invoke-WebRequest -UseBasicParsing -OutFile $exe "https://github.com/igor-borovoi/neo/releases/latest/download/neo-zig-windows-$arch.exe"
    & $exe @args
  } finally {
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
} @args
