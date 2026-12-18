# Windows version of web-dev-keys.sh: hotkey listener for `task web:dev`.
# Runs next to the server and the file watcher and reads the console directly.
param([string]$Url)

Set-Location (Join-Path $PSScriptRoot '..')

# Without a console there are no keys to read; leave the server running
if ([Console]::IsInputRedirected) { exit 0 }

Add-Type -Namespace NeoDev -Name Keys -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern bool GenerateConsoleCtrlEvent(uint ev, uint group);
'@

function Show-Help {
    Write-Host ''
    Write-Host '  Hotkeys:'
    Write-Host "    o / Space      open $Url in the browser"
    Write-Host '    r              rebuild the wasm bundle now'
    Write-Host '    h              show hotkeys'
    Write-Host '    q / Esc / ^C   stop the dev server'
    Write-Host ''
}

# Ctrl+C event to every process on this console (server, watcher, Task, this
# script), same as pressing Ctrl+C
function Stop-All {
    $null = [NeoDev.Keys]::GenerateConsoleCtrlEvent(0, 0)
    Start-Sleep -Seconds 5
    exit 0
}

Show-Help
while ($true) {
    $key = [Console]::ReadKey($true)
    if ($key.Key -eq [ConsoleKey]::Escape) { Stop-All }
    switch -CaseSensitive ($key.KeyChar) {
        'o' { Start-Process $Url }
        ' ' { Start-Process $Url }
        'r' {
            Write-Host 'rebuilding...'
            zig build wasm
            if ($LASTEXITCODE -eq 0) { Write-Host 'rebuilt - the page reloads if anything changed' }
        }
        'h' { Show-Help }
        'q' { Stop-All }
    }
}
