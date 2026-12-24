# At every boot and logon: pull the latest lists, then run block.py as SYSTEM.
#   powershell -ExecutionPolicy Bypass -File .\install-windows.ps1
#Requires -RunAsAdministrator

$Url  = 'https://github.com/CalmApe/hostsy.git'
$Dest = Join-Path $env:ProgramFiles 'hostsy'   # only admins can write here
$Repo = Join-Path $Dest 'repo'
$Fwd  = $Dest -replace '\\', '/'

# SYSTEM must not run programs that a normal user could replace.
function Assert-MachineWide($Path, $Name) {
    if (-not $Path -or -not $Path.StartsWith("$env:ProgramFiles\", 'OrdinalIgnoreCase')) {
        throw "$Name must be installed for all users under $env:ProgramFiles (found: '$Path')."
    }
}

$Git = (Get-Command git.exe -ErrorAction SilentlyContinue).Source
Assert-MachineWide $Git 'Git'

$Python = $null
foreach ($cmd in 'py', 'python') {
    if (Get-Command $cmd -ErrorAction SilentlyContinue) {
        $found = & $cmd -c "import sys, tomllib; print(sys.executable)" 2>$null
        if ($LASTEXITCODE -eq 0) { $Python = $found; break }
    }
}
Assert-MachineWide $Python 'Python 3.11+'

New-Item -ItemType Directory -Force -Path $Dest | Out-Null

# Keep an own clone, so your normal account cannot change what SYSTEM runs.
if (-not (Test-Path (Join-Path $Repo '.git'))) {
    & $Git clone $Url $Repo
    if ($LASTEXITCODE -ne 0) { throw 'Clone failed.' }
}
& $Git -c "safe.directory=$Fwd/repo" -C $Repo remote set-url origin $Url

$RunScript = @'
$ErrorActionPreference = 'Continue'
$Log = '__DEST__\last-run.log'
$Git = '__GIT__'
$Python = '__PYTHON__'
$Safe = 'safe.directory=__FWD__/repo'
Set-Location '__DEST__\repo' -ErrorAction Stop
Get-Date | Out-File $Log

function Invoke-Logged($Exe, [string[]]$Arguments) {
    & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } | Out-File $Log -Append
}

# Block right away with the lists already here (also works offline).
Invoke-Logged $Python @('block.py')

# The network may need a while after boot, so try several times.
foreach ($attempt in 1..12) {
    Invoke-Logged $Git @('-c', $Safe, 'fetch', '--quiet', 'origin')
    if ($LASTEXITCODE -eq 0) {
        Invoke-Logged $Git @('-c', $Safe, 'reset', '--hard', '@{upstream}')
        if ($LASTEXITCODE -ne 0) { exit 1 }
        Invoke-Logged $Python @('block.py')
        exit $LASTEXITCODE
    }
    Start-Sleep -Seconds 10
}
'Could not pull, kept the previous lists.' | Out-File $Log -Append
exit 1
'@

# Double any single quotes, because the values go into '...' strings.
$values = @{
    '__DEST__' = $Dest; '__FWD__' = $Fwd
    '__GIT__' = $Git; '__PYTHON__' = $Python
}
foreach ($name in $values.Keys) {
    $RunScript = $RunScript.Replace($name, $values[$name].Replace("'", "''"))
}
$RunFile = Join-Path $Dest 'run.ps1'
Set-Content -Path $RunFile -Value $RunScript -Encoding UTF8

$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$RunFile`""
# "At logon" too: with Fast Startup, "at startup" does not fire after a shutdown.
$triggers = (New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15)

Register-ScheduledTask -TaskName 'hostsy' -Action $action -Trigger $triggers `
    -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
Start-ScheduledTask -TaskName 'hostsy'
Write-Host "Installed. Check the result in a minute: Get-Content '$Dest\last-run.log'"
