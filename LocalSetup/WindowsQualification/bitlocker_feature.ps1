# Guest-only optional-feature setup. This phase never formats/encrypts a disk.
$ErrorActionPreference='Stop'
$mutex=New-Object Threading.Mutex($false,'Global\TernDriveOwnedQualification')
if (-not $mutex.WaitOne(60000)) { throw 'Another owned guest task is active' }
$port=New-Object System.IO.Ports.SerialPort COM1,115200,None,8,one
$port.Encoding=[Text.UTF8Encoding]::new($false);$port.Open()
function Emit([string]$kind,$value) { $port.WriteLine((@{kind=$kind;value=$value;utc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json -Depth 10 -Compress)) }
try {
    $request=Get-Content "$PSScriptRoot\request.json" -Raw | ConvertFrom-Json
    if ($request.schema -ne 1 -or $request.phase -ne 'bitlocker-feature-enable') { throw 'Invalid guest feature request' }
    Emit 'begin' @{nonce=$request.nonce;phase=$request.phase}
    $disks=@(Get-Disk)
    $data=@($disks | Where-Object { $_.Size -eq 1073741824 -and $_.SerialNumber.Trim() -eq 'TDWINFIXTURE0001' -and -not $_.IsBoot -and -not $_.IsSystem })
    if ($disks.Count -ne 2 -or $data.Count -ne 1 -or $data[0].PartitionStyle -ne 'RAW') { throw 'Unexpected guest fixture topology' }
    $feature=Get-WindowsFeature -Name BitLocker
    Emit 'featureBefore' @($feature | Select-Object Name,Installed,InstallState)
    if (-not $feature.Installed) {
        $result=Install-WindowsFeature -Name BitLocker -IncludeAllSubFeature -IncludeManagementTools -Restart:$false
        Emit 'featureInstall' ($result | Select-Object Success,RestartNeeded,ExitCode,FeatureResult)
        if (-not $result.Success) { throw 'Owned guest BitLocker feature installation did not succeed' }
    }
    Emit 'featureAfter' @(Get-WindowsFeature -Name BitLocker | Select-Object Name,Installed,InstallState)
    Emit 'success' @{nonce=$request.nonce;phase=$request.phase;scope='Guest feature installation only; data disk remains unformatted'}
    $port.Close();& shutdown.exe /s /t 0
} catch {
    Emit 'failure' @{message=$_.Exception.Message;stack=$_.ScriptStackTrace};$port.Close();exit 1
} finally { $mutex.ReleaseMutex();$mutex.Dispose() }
