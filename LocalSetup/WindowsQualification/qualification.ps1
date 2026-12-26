# Runs only inside the harness-created Windows evaluation guest.
$ErrorActionPreference = 'Stop'
$mutex = New-Object Threading.Mutex($false, 'Global\TernDriveOwnedQualification')
if (-not $mutex.WaitOne(0)) { exit 0 }
$port = New-Object System.IO.Ports.SerialPort COM1,115200,None,8,one
$port.Encoding = [Text.UTF8Encoding]::new($false)
$port.Open()
function Emit([string]$kind, $value) {
    $line = @{ kind=$kind; value=$value; utc=[DateTime]::UtcNow.ToString('o') } | ConvertTo-Json -Depth 10 -Compress
    $port.WriteLine($line)
}
function Run-ReadOnly([string]$tool, [string[]]$arguments) {
    $output = (& $tool @arguments 2>&1 | Out-String)
    $code = $LASTEXITCODE
    Emit 'command' @{tool=$tool; arguments=$arguments; exitCode=$code; output=$output}
    if ($code -ne 0) { throw "Read-only command $tool returned $code" }
    if ($tool -eq 'fsutil.exe' -and $arguments[0] -eq 'dirty' -and $output -notmatch '(?i)is not dirty') { throw 'Windows did not report a clean dirty bit' }
}
try {
    Start-Sleep -Seconds 20
    $config = Get-Content "$PSScriptRoot\identity.json" -Raw | ConvertFrom-Json
    $seeds = @(Get-PSDrive -PSProvider FileSystem | Where-Object { Test-Path ($_.Root + 'TernDriveOwnedSeed\request.json') })
    if ($seeds.Count -ne 1) { throw 'Expected exactly one owned seed CD' }
    $seed = $seeds[0].Root + 'TernDriveOwnedSeed'
    $request = Get-Content "$seed\request.json" -Raw | ConvertFrom-Json
    if ($request.schema -ne 1 -or $request.nonce -ne $config.nonce -or $request.phase -notin @('initialize','verify')) { throw 'Seed identity/phase mismatch' }
    Emit 'begin' @{nonce=$config.nonce; phase=$request.phase; os=(Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture)}
    $driver = "$env:SystemRoot\System32\drivers\ntfs.sys"
    $sig = Get-AuthenticodeSignature $driver
    Emit 'windowsNTFSDriver' @{sha256=(Get-FileHash $driver -Algorithm SHA256).Hash; version=(Get-Item $driver).VersionInfo.FileVersion; signatureStatus=$sig.Status.ToString(); signer=$sig.SignerCertificate.Subject}
    $allDisks = @(Get-Disk)
    Emit 'disks' @($allDisks | Select-Object Number,SerialNumber,Size,PartitionStyle,IsBoot,IsSystem,IsOffline)
    if ($allDisks.Count -ne 2) { throw 'Unexpected number of guest disks' }
    $matches = @($allDisks | Where-Object { $_.Size -eq 1073741824 -and $_.SerialNumber.Trim() -eq 'TDWINFIXTURE0001' -and -not $_.IsBoot -and -not $_.IsSystem })
    if ($matches.Count -ne 1) { throw 'Owned guest fixture identity is not unique' }
    $disk = $matches[0]
    if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
    if ($request.phase -eq 'initialize') {
        if ($disk.PartitionStyle -ne 'RAW') { throw 'Initialization is one-use; fixture is not RAW' }
        Initialize-Disk -Number $disk.Number -PartitionStyle MBR
        $part = New-Partition -DiskNumber $disk.Number -Offset 1048576 -UseMaximumSize -DriveLetter T
        Format-Volume -DriveLetter T -FileSystem NTFS -AllocationUnitSize 4096 -NewFileSystemLabel TDWINFIX -Confirm:$false | Out-Null
        New-Item -ItemType Directory 'T:\WindowsOrigin' | Out-Null
        Copy-Item "$seed\payload.bin" 'T:\WindowsOrigin\payload.bin'
        for ($i=0; $i -lt 64; $i++) { [IO.File]::WriteAllText(('T:\WindowsOrigin\record-{0:D3}.txt' -f $i), "Windows NTFS record $i`r`n$($config.nonce)`r`n", [Text.UTF8Encoding]::new($false)) }
        [IO.File]::WriteAllText('T:\WindowsOrigin\café-日本語.txt', "Unicode Windows origin`r`n$($config.nonce)`r`n", [Text.UTF8Encoding]::new($false))
    } else {
        if ($disk.PartitionStyle -ne 'MBR') { throw 'Verification requires the original MBR fixture' }
        $parts = @(Get-Partition -DiskNumber $disk.Number)
        if ($parts.Count -ne 1 -or $parts[0].Offset -ne 1048576) { throw 'Unexpected fixture partition geometry' }
        $part = $parts[0]
        if ($part.DriveLetter -ne 'T') { Set-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -NewDriveLetter T }
    }
    $volume = Get-Volume -DriveLetter T
    if ($volume.FileSystem -ne 'NTFS' -or $volume.FileSystemLabel -ne 'TDWINFIX') { throw 'Unexpected filesystem or label' }
    Emit 'partition' (Get-Partition -DriveLetter T | Select-Object DiskNumber,PartitionNumber,Offset,Size,DriveLetter)
    Run-ReadOnly 'fsutil.exe' @('fsinfo','ntfsinfo','T:')
    $manifest = @(Get-ChildItem 'T:\' -File -Recurse | ForEach-Object { @{path=$_.FullName.Substring(3).Replace('\','/'); bytes=$_.Length; sha256=(Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()} })
    Emit 'manifest' $manifest
    if ($request.phase -eq 'verify') {
        foreach ($expected in $request.expected) {
            $found = @($manifest | Where-Object { $_.path -ceq $expected.path })
            if ($found.Count -ne 1 -or $found[0].sha256 -ne $expected.sha256 -or $found[0].bytes -ne $expected.bytes) { throw "Byte mismatch: $($expected.path)" }
        }
        if ($request.expected.Count -lt 67) { throw 'Missing round-trip expectations' }
        Emit 'verifiedBytes' @{count=$request.expected.Count}
        [IO.File]::WriteAllText('T:\WindowsRoundTrip.txt', "Windows read macOS output and wrote again`r`n$($config.nonce)`r`n", [Text.UTF8Encoding]::new($false))
        Emit 'windowsFinalWrite' @{path='WindowsRoundTrip.txt'; sha256=(Get-FileHash 'T:\WindowsRoundTrip.txt' -Algorithm SHA256).Hash.ToLowerInvariant()}
    }
    Write-VolumeCache -DriveLetter T
    Run-ReadOnly 'fsutil.exe' @('dirty','query','T:')
    Run-ReadOnly 'chkdsk.exe' @('T:')
    Write-VolumeCache -DriveLetter T
    Set-Disk -Number $disk.Number -IsOffline $true
    Emit 'cleanOffline' @{nonce=$config.nonce; phase=$request.phase; diskNumber=$disk.Number}
    Emit 'success' @{nonce=$config.nonce; phase=$request.phase}
    $port.Close()
    & shutdown.exe /s /t 0
} catch {
    Emit 'failure' @{message=$_.Exception.Message; stack=$_.ScriptStackTrace}
    $port.Close()
    # Preserve the guest and fixture for diagnosis. No retry, repair or forced shutdown.
    exit 1
} finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
