# No-format Windows verification of a separately leased, Mac-created NTFS image.
$ErrorActionPreference='Stop'
$mutex=New-Object Threading.Mutex($false,'Global\TernDriveOwnedQualification')
if (-not $mutex.WaitOne(60000)) { throw 'Another owned guest task is active' }
$port=New-Object System.IO.Ports.SerialPort COM1,115200,None,8,one
$port.Encoding=[Text.UTF8Encoding]::new($false);$port.Open()
function Emit([string]$kind,$value) { $port.WriteLine((@{kind=$kind;value=$value;utc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json -Depth 10 -Compress)) }
function Run([string]$tool,[string[]]$arguments) {
    $output=(& $tool @arguments 2>&1 | Out-String);$code=$LASTEXITCODE
    Emit 'command' @{tool=$tool;arguments=$arguments;exitCode=$code;output=$output}
    if ($code -ne 0) { throw "$tool returned $code" }
    if ($arguments[0] -eq 'dirty' -and $output -notmatch '(?i)is not dirty') { throw 'Dirty-bit result was not clean' }
    if ($tool -eq 'chkdsk.exe' -and $output -notmatch '(?i)found no problems') { throw 'Windows did not report a clean read-only filesystem check' }
}
try {
    $request=Get-Content "$PSScriptRoot\request.json" -Raw | ConvertFrom-Json
    if ($request.schema -ne 1 -or $request.phase -ne 'mac-origin-verify' -or $request.expected.Count -lt 1 -or $request.expected.Count -gt 1024 -or $request.partitionBytes -lt 67108864 -or $request.partitionBytes -gt 536870912) { throw 'Invalid bounded Mac-origin request' }
    Emit 'begin' @{nonce=$request.nonce;phase=$request.phase;os=(Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture)}
    $driver="$env:SystemRoot\System32\drivers\ntfs.sys";$signature=Get-AuthenticodeSignature $driver
    Emit 'windowsNTFSDriver' @{sha256=(Get-FileHash $driver -Algorithm SHA256).Hash;version=(Get-Item $driver).VersionInfo.FileVersion;signatureStatus=$signature.Status.ToString();signer=$signature.SignerCertificate.Subject}
    # Inventory only; never enables a feature or creates an encryption protector.
    try {
        Emit 'bitLockerFeatureInventory' @(Get-WindowsFeature -Name BitLocker | Select-Object Name,Installed,InstallState)
    } catch {
        Emit 'bitLockerFeatureInventoryUnavailable' @{message=$_.Exception.Message}
    }
    $all=@(Get-Disk)
    if ($all.Count -ne 2) { throw 'Unexpected guest disk count' }
    $matches=@($all | Where-Object { $_.Size -eq 1073741824 -and $_.SerialNumber.Trim() -eq 'TDWINFIXTURE0001' -and -not $_.IsBoot -and -not $_.IsSystem })
    if ($matches.Count -ne 1 -or $matches[0].PartitionStyle -ne 'MBR') { throw 'Imported owned fixture identity mismatch' }
    $disk=$matches[0]
    if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
    $parts=@(Get-Partition -DiskNumber $disk.Number)
    if ($parts.Count -ne 1 -or $parts[0].Offset -ne 1048576 -or $parts[0].Size -ne $request.partitionBytes) { throw 'Imported NTFS extent mismatch' }
    if ($parts[0].DriveLetter -ne 'T') { Set-Partition -DiskNumber $disk.Number -PartitionNumber $parts[0].PartitionNumber -NewDriveLetter T }
    $volume=Get-Volume -DriveLetter T
    if ($volume.FileSystem -ne 'NTFS' -or $volume.FileSystemLabel -ne $request.label) { throw 'Imported filesystem/label mismatch' }
    Run 'fsutil.exe' @('fsinfo','ntfsinfo','T:')
    Run 'fsutil.exe' @('8dot3name','query','T:')
    foreach ($entry in $request.expected) {
        $path='T:\'+$entry.path.Replace('/','\')
        if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $entry.sha256) { throw "Mac-origin byte mismatch: $($entry.path)" }
    }
    Emit 'verifiedBytes' @{count=$request.expected.Count}
    if (Test-Path -LiteralPath 'T:\WindowsRoundTrip.txt') { throw 'Refusing to overwrite a pre-existing return file' }
    [IO.File]::WriteAllText('T:\WindowsRoundTrip.txt',"Written by the genuine Windows NTFS driver after verifying Mac-origin files`r`n$($request.nonce)`r`n",[Text.UTF8Encoding]::new($false))
    Emit 'windowsFinalWrite' @{path='WindowsRoundTrip.txt';bytes=(Get-Item 'T:\WindowsRoundTrip.txt').Length;sha256=(Get-FileHash 'T:\WindowsRoundTrip.txt' -Algorithm SHA256).Hash.ToLowerInvariant()}
    Write-VolumeCache -DriveLetter T
    Run 'fsutil.exe' @('dirty','query','T:')
    Run 'chkdsk.exe' @('T:')
    Write-VolumeCache -DriveLetter T
    Set-Disk -Number $disk.Number -IsOffline $true
    Emit 'cleanOffline' @{nonce=$request.nonce;phase=$request.phase}
    Emit 'success' @{nonce=$request.nonce;phase=$request.phase}
    $port.Close();& shutdown.exe /s /t 0
} catch {
    Emit 'failure' @{message=$_.Exception.Message;stack=$_.ScriptStackTrace};$port.Close();exit 1
} finally { $mutex.ReleaseMutex();$mutex.Dispose() }
