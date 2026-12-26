# Fixed guest-only experiment on an independently cloned disposable NTFS disk.
$ErrorActionPreference = 'Stop'
$mutex = New-Object Threading.Mutex($false, 'Global\TernDriveOwnedQualification')
if (-not $mutex.WaitOne(60000)) { throw 'Existing guest qualification task still owns the fixture' }
$port = New-Object System.IO.Ports.SerialPort COM1,115200,None,8,one
$port.Encoding = [Text.UTF8Encoding]::new($false)
$port.Open()
function Emit([string]$kind, $value) {
    $port.WriteLine((@{kind=$kind; value=$value; utc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json -Depth 10 -Compress))
}
function Run([string]$tool,[string[]]$arguments) {
    $output=(& $tool @arguments 2>&1 | Out-String); $code=$LASTEXITCODE
    Emit 'command' @{tool=$tool; arguments=$arguments; exitCode=$code; output=$output}
    if ($code -ne 0) { throw "$tool returned $code" }
    if ($arguments[0] -eq 'dirty' -and $output -notmatch '(?i)is not dirty') { throw 'Windows did not report a clean dirty bit' }
}
try {
    $request=Get-Content "$PSScriptRoot\request.json" -Raw | ConvertFrom-Json
    if ($request.schema -ne 1 -or $request.phase -ne 'flag-experiment' -or $request.setting -notin @(0,1) -or $request.expected.Count -ne 66) { throw 'Invalid bounded experiment request' }
    $disks=@(Get-Disk)
    if ($disks.Count -ne 2) { throw 'Unexpected guest disks' }
    $matches=@($disks | Where-Object { $_.Size -eq 1073741824 -and $_.SerialNumber.Trim() -eq 'TDWINFIXTURE0001' -and -not $_.IsBoot -and -not $_.IsSystem })
    if ($matches.Count -ne 1 -or $matches[0].PartitionStyle -ne 'MBR') { throw 'Cloned fixture identity mismatch' }
    $disk=$matches[0]
    if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
    $parts=@(Get-Partition -DiskNumber $disk.Number)
    if ($parts.Count -ne 1 -or $parts[0].Offset -ne 1048576 -or $parts[0].Size -ne 1071644672) { throw 'Unexpected cloned partition extent' }
    if ($parts[0].DriveLetter -ne 'T') { Set-Partition -DiskNumber $disk.Number -PartitionNumber $parts[0].PartitionNumber -NewDriveLetter T }
    $volume=Get-Volume -DriveLetter T
    if ($volume.FileSystem -ne 'NTFS' -or $volume.FileSystemLabel -ne 'TDWINFIX') { throw 'Unexpected cloned filesystem' }
    Emit 'experimentBegin' @{nonce=$request.nonce; phase=$request.phase; setting=$request.setting}
    Run 'fsutil.exe' @('8dot3name','query','T:')
    # Only the documented per-volume form is accepted. No system policy writes.
    Run 'fsutil.exe' @('8dot3name','set','T:',([string]$request.setting))
    Run 'fsutil.exe' @('8dot3name','query','T:')
    foreach ($entry in $request.expected) {
        $path='T:\'+$entry.path.Replace('/','\')
        if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $entry.sha256) { throw "Original byte mismatch: $($entry.path)" }
    }
    Emit 'verifiedBytes' @{count=$request.expected.Count}
    Write-VolumeCache -DriveLetter T
    Run 'fsutil.exe' @('dirty','query','T:')
    Run 'chkdsk.exe' @('T:')
    Write-VolumeCache -DriveLetter T
    Set-Disk -Number $disk.Number -IsOffline $true
    Emit 'cleanOffline' @{nonce=$request.nonce; phase=$request.phase}
    Emit 'success' @{nonce=$request.nonce; phase=$request.phase; setting=$request.setting}
    $port.Close()
    & shutdown.exe /s /t 0
} catch {
    Emit 'failure' @{message=$_.Exception.Message; stack=$_.ScriptStackTrace}
    $port.Close()
    exit 1
} finally {
    $mutex.ReleaseMutex(); $mutex.Dispose()
}
