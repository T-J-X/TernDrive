# Read-only public TxF queries on an independent clone of the owned Windows corpus.
$ErrorActionPreference='Stop'
$mutex=New-Object Threading.Mutex($false,'Global\TernDriveOwnedQualification')
if (-not $mutex.WaitOne(60000)) { throw 'Another owned guest task is active' }
$port=New-Object System.IO.Ports.SerialPort COM1,115200,None,8,one
$port.Encoding=[Text.UTF8Encoding]::new($false);$port.Open()
function Emit([string]$kind,$value) { $port.WriteLine((@{kind=$kind;value=$value;utc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json -Depth 14 -Compress)) }
function Check([string]$tool,[string[]]$arguments) {
    $output=(& $tool @arguments 2>&1 | Out-String);$code=$LASTEXITCODE
    Emit 'command' @{tool=$tool;arguments=$arguments;exitCode=$code;output=$output}
    if ($code -ne 0) { throw 'Owned clone health command failed' }
    if ($arguments[0] -eq 'dirty' -and $output -notmatch '(?i)is not dirty') { throw 'Dirty bit is not clear' }
    if ($tool -eq 'chkdsk.exe' -and $output -notmatch '(?i)found no problems') { throw 'Filesystem check did not pass' }
}
try {
    $request=Get-Content "$PSScriptRoot\request.json" -Raw | ConvertFrom-Json
    if ($request.schema -ne 1 -or $request.phase -ne 'txf-observe' -or $request.expected.Count -ne 66) { throw 'Invalid owned TxF query request' }
    Emit 'begin' @{nonce=$request.nonce;phase=$request.phase}
    $all=@(Get-Disk)
    $fixtureDisks=@($all | Where-Object { $_.Size -eq 1073741824 -and $_.SerialNumber.Trim() -eq 'TDWINFIXTURE0001' -and -not $_.IsBoot -and -not $_.IsSystem })
    if ($all.Count -ne 2 -or $fixtureDisks.Count -ne 1 -or $fixtureDisks[0].PartitionStyle -ne 'MBR') { throw 'Owned clone identity mismatch' }
    $disk=$fixtureDisks[0]
    if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
    $parts=@(Get-Partition -DiskNumber $disk.Number)
    if ($parts.Count -ne 1 -or $parts[0].Offset -ne 1048576 -or $parts[0].Size -ne 1071644672) { throw 'Owned clone extent mismatch' }
    if ($parts[0].DriveLetter -ne 'T') { Set-Partition -DiskNumber $disk.Number -PartitionNumber $parts[0].PartitionNumber -NewDriveLetter T }
    $volume=Get-Volume -DriveLetter T
    if ($volume.FileSystem -ne 'NTFS' -or $volume.FileSystemLabel -ne 'TDWINFIX') { throw 'Owned clone filesystem mismatch' }
    foreach ($entry in $request.expected) {
        $path='T:\'+$entry.path.Replace('/','\')
        if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $entry.sha256) { throw 'Owned Windows corpus changed' }
    }
    Emit 'verifiedBytes' @{count=$request.expected.Count}
    $driver="$env:SystemRoot\System32\drivers\ntfs.sys"
    Emit 'windowsNTFSDriver' @{sha256=(Get-FileHash $driver -Algorithm SHA256).Hash;version=(Get-Item $driver).VersionInfo.FileVersion}
    . "$PSScriptRoot\txf_queries.ps1"
    Emit 'windowsTxFObservation' (Invoke-TernDriveTxFReadOnlyQueries)
    # Control errors (including RM_NOT_ACTIVE) remain observations, never repair triggers.
    Check 'fsutil.exe' @('dirty','query','T:')
    Check 'chkdsk.exe' @('T:')
    Write-VolumeCache -DriveLetter T
    Set-Disk -Number $disk.Number -IsOffline $true
    Emit 'cleanOffline' @{nonce=$request.nonce;phase=$request.phase}
    Emit 'success' @{nonce=$request.nonce;phase=$request.phase;scope='Queries observed; no writable admission inferred'}
    $port.Close();& shutdown.exe /s /t 0
} catch {
    Emit 'failure' @{message=$_.Exception.Message;stack=$_.ScriptStackTrace};$port.Close();exit 1
} finally { $mutex.ReleaseMutex();$mutex.Dispose() }
