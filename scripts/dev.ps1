# Windows version of dev.sh, for `task dev`: runs the native app, rebuilding
# and restarting it on source changes. On Windows `bash` is usually the WSL
# launcher, which has no access to the Windows zig, so this is PowerShell.
# One loop owns the app, so there is never more than one.
Set-Location (Join-Path $PSScriptRoot '..')

# The app is killed outright on a rebuild and cannot restore the console
# itself, so the modes are saved here and put back after each kill.
Add-Type -Namespace NeoDev -Name Con -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int n);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint mode);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint mode);
'@
$hIn = [NeoDev.Con]::GetStdHandle(-10)
$hOut = [NeoDev.Con]::GetStdHandle(-11)
$inMode = [uint32]0
$outMode = [uint32]0
$haveIn = [NeoDev.Con]::GetConsoleMode($hIn, [ref]$inMode)
$haveOut = [NeoDev.Con]::GetConsoleMode($hOut, [ref]$outMode)

function Restore-Console {
    $esc = [char]27
    # reset colors, show the cursor, leave the alternate screen
    [Console]::Write("$esc[0m$esc[?25h$esc[?1049l")
    if ($haveOut) { $null = [NeoDev.Con]::SetConsoleMode($hOut, $outMode) }
    if ($haveIn) { $null = [NeoDev.Con]::SetConsoleMode($hIn, $inMode) }
}

function Test-Changed([datetime]$since) {
    $files = @(Get-ChildItem src -Recurse -Filter *.zig -File) + @(Get-Item build.zig)
    foreach ($f in $files) {
        if ($f.LastWriteTimeUtc -gt $since) { return $true }
    }
    return $false
}

# Start-Process joins the arguments with spaces and does no quoting
$appArgs = @($args | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } })

$app = $null
try {
    while ($true) {
        $stamp = [datetime]::UtcNow # before the build, so that edits made during it count
        zig build
        if ($LASTEXITCODE -eq 0) {
            $start = @{ FilePath = 'zig-out\bin\neo-zig.exe'; NoNewWindow = $true; PassThru = $true }
            if ($appArgs.Count -gt 0) { $start.ArgumentList = $appArgs }
            $app = Start-Process @start
            $null = $app.Handle # keeps ExitCode readable after the app exits
            while (-not $app.HasExited -and -not (Test-Changed $stamp)) { Start-Sleep -Milliseconds 300 }
            if ($app.HasExited) {
                $status = $app.ExitCode
                $app = $null
                exit $status # quit with q
            }
            Stop-Process -InputObject $app -Force
            $app.WaitForExit()
            $app = $null
            Restore-Console
        } else {
            Write-Host 'Build failed, waiting for changes (Ctrl+C to quit)'
            while (-not (Test-Changed $stamp)) { Start-Sleep -Milliseconds 300 }
        }
    }
} finally {
    if ($app -and -not $app.HasExited) {
        Stop-Process -InputObject $app -Force
        $app.WaitForExit()
        Restore-Console
    }
}
