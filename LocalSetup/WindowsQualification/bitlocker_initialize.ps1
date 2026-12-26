# Owned guest-only encrypted fixture. Secrets use COM2 only, never evidence COM1.
$ErrorActionPreference='Stop';$VerbosePreference='SilentlyContinue';$DebugPreference='SilentlyContinue';$ProgressPreference='SilentlyContinue';$WarningPreference='SilentlyContinue'
$mutex=New-Object Threading.Mutex($false,'Global\TernDriveOwnedQualification')
if (-not $mutex.WaitOne(60000)) { throw 'Another owned guest task is active' }
$port=New-Object System.IO.Ports.SerialPort COM1,115200,None,8,one
$port.Encoding=[Text.UTF8Encoding]::new($false);$port.Open()
$secretPort=$null;$secure=$null;$frame=$null;$randomBytes=$null;$password=$null;$phase='preflight'
function Emit([string]$kind,$value) { $port.WriteLine((@{kind=$kind;value=$value;utc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json -Depth 8 -Compress)) }
function Check([string]$tool,[string[]]$arguments) {
    $output=(& $tool @arguments 2>&1 | Out-String);$code=$LASTEXITCODE
    Emit 'command' @{tool=$tool;arguments=$arguments;exitCode=$code;output=$output}
    if ($code -ne 0) { throw 'Owned fixture health command failed' }
    if ($arguments[0] -eq 'dirty' -and $output -notmatch '(?i)is not dirty') { throw 'Dirty bit is not clear' }
    if ($tool -eq 'chkdsk.exe' -and $output -notmatch '(?i)found no problems') { throw 'Filesystem check did not pass' }
}
try {
    $request=Get-Content "$PSScriptRoot\request.json" -Raw | ConvertFrom-Json
    if ($request.schema -ne 1 -or $request.phase -ne 'bitlocker-initialize' -or $request.partitionBytes -ne 268435456 -or $request.partitionOffset -ne 33554432) { throw 'Invalid encrypted fixture request' }
    Emit 'begin' @{nonce=$request.nonce;phase=$request.phase;fixtureID=$request.fixtureID}
    if (-not (Get-WindowsFeature -Name BitLocker).Installed) { throw 'Guest feature is not installed' }
    $all=@(Get-Disk)
    $fixtureDisks=@($all | Where-Object { $_.Size -eq 1073741824 -and $_.SerialNumber.Trim() -eq 'TDWINFIXTURE0001' -and -not $_.IsBoot -and -not $_.IsSystem })
    if ($all.Count -ne 2 -or $fixtureDisks.Count -ne 1 -or $fixtureDisks[0].PartitionStyle -ne 'RAW') { throw 'Owned RAW fixture identity mismatch' }
    $disk=$fixtureDisks[0]
    if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
    $phase='format-new-owned-fixture'
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT | Out-Null
    $partition=New-Partition -DiskNumber $disk.Number -Offset $request.partitionOffset -Size $request.partitionBytes -DriveLetter T
    if ($partition.Offset -ne $request.partitionOffset -or $partition.Size -ne $request.partitionBytes) { throw 'Created extent mismatch' }
    Format-Volume -DriveLetter T -FileSystem NTFS -AllocationUnitSize 4096 -NewFileSystemLabel 'TDBITLOCKER' -Confirm:$false | Out-Null
    [IO.File]::WriteAllText('T:\hello.txt',"Owned Windows BitLocker fixture`r`n$($request.fixtureID)`r`n",[Text.UTF8Encoding]::new($false))
    [byte[]]$pattern=0..255;[byte[]]$payload=New-Object byte[] 1048576
    for ($offset=0;$offset -lt $payload.Length;$offset+=256) { [Array]::Copy($pattern,0,$payload,$offset,256) }
    [IO.File]::WriteAllBytes('T:\payload.bin',$payload)
    $files=@('hello.txt','payload.bin' | ForEach-Object { @{relativePath=$_;bytes=(Get-Item -LiteralPath ('T:\'+$_)).Length;sha256=(Get-FileHash -LiteralPath ('T:\'+$_) -Algorithm SHA256).Hash.ToLowerInvariant()} })
    Emit 'manifest' $files
    Emit 'partition' @{offset=$partition.Offset;bytes=$partition.Size;gptType=$partition.GptType;diskNumber=$disk.Number}
    Check 'chkdsk.exe' @('T:')
    $phase='private-credential-transport'
    $secretPort=New-Object System.IO.Ports.SerialPort COM2,115200,None,8,one
    $secretPort.Encoding=[Text.ASCIIEncoding]::new();$secretPort.NewLine="`n";$secretPort.ReadTimeout=60000;$secretPort.WriteTimeout=10000;$secretPort.Open()
    $secretPort.WriteLine('TDBEGIN1')
    if ($secretPort.ReadLine() -ne 'TDREADY1') { throw 'Private broker is unavailable' }
    $randomBytes=New-Object byte[] 30
    $rng=[Security.Cryptography.RandomNumberGenerator]::Create();$rng.GetBytes($randomBytes);$rng.Dispose()
    $password='Bde!'+([BitConverter]::ToString($randomBytes)).Replace('-','').ToLowerInvariant()
    $secure=ConvertTo-SecureString -String $password -AsPlainText -Force
    $frame=New-Object byte[] 72
    [Array]::Copy([Text.Encoding]::ASCII.GetBytes('BDE1'),0,$frame,0,4);$frame[4]=1;$frame[5]=0;$frame[6]=0;$frame[7]=64
    [Array]::Copy([Text.Encoding]::ASCII.GetBytes($password),0,$frame,8,64)
    $secretPort.Write($frame,0,$frame.Length)
    if ($secretPort.ReadLine() -ne 'TDKEYOK1') { throw 'Private broker did not retain the credential' }
    $secretPort.Close();$secretPort.Dispose();$secretPort=$null
    [Array]::Clear($frame,0,$frame.Length);$frame=$null
    [Array]::Clear($randomBytes,0,$randomBytes.Length);$randomBytes=$null;$password=$null
    $phase='enable-encryption'
    $null=Enable-BitLocker -MountPoint 'T:' -EncryptionMethod XtsAes128 -UsedSpaceOnly -PasswordProtector -Password $secure
    $secure.Dispose();$secure=$null
    $deadline=[DateTime]::UtcNow.AddMinutes(10)
    do {
        $volume=Get-BitLockerVolume -MountPoint 'T:'
        Emit 'encryptionProgress' @{status=$volume.VolumeStatus.ToString();percent=$volume.EncryptionPercentage;method=$volume.EncryptionMethod.ToString();protection=$volume.ProtectionStatus.ToString()}
        if ($volume.VolumeStatus.ToString() -eq 'FullyEncrypted') { break }
        if ([DateTime]::UtcNow -gt $deadline) { throw 'Encryption deadline exceeded; no forced interruption' }
        Start-Sleep -Seconds 2
    } while ($true)
    if ($volume.EncryptionPercentage -ne 100 -or $volume.EncryptionMethod.ToString() -ne 'XtsAes128' -or $volume.ProtectionStatus.ToString() -ne 'On') { throw 'Encrypted volume status mismatch' }
    $phase='verify-and-offline'
    foreach ($file in $files) {
        if ((Get-FileHash -LiteralPath ('T:\'+$file.relativePath) -Algorithm SHA256).Hash.ToLowerInvariant() -ne $file.sha256) { throw 'Encrypted Windows file bytes changed' }
    }
    Write-VolumeCache -DriveLetter T
    Check 'fsutil.exe' @('dirty','query','T:')
    Check 'chkdsk.exe' @('T:')
    Write-VolumeCache -DriveLetter T
    Set-Disk -Number $disk.Number -IsOffline $true
    Emit 'cleanOffline' @{nonce=$request.nonce;phase=$request.phase}
    Emit 'success' @{nonce=$request.nonce;phase=$request.phase;fixtureID=$request.fixtureID;encryptionMethod='XtsAes128';protection='On'}
    $port.Close();& shutdown.exe /s /t 0
} catch {
    # Error messages/PowerShell objects are intentionally excluded after secret generation.
    Emit 'failure' @{phase=$phase;hresult=$_.Exception.HResult};$port.Close();exit 1
} finally {
    if ($secretPort) { $secretPort.Close();$secretPort.Dispose() }
    if ($secure) { $secure.Dispose() }
    if ($frame) { [Array]::Clear($frame,0,$frame.Length) }
    if ($randomBytes) { [Array]::Clear($randomBytes,0,$randomBytes.Length) }
    $password=$null;$mutex.ReleaseMutex();$mutex.Dispose()
}
