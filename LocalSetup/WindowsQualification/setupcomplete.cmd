@echo off
schtasks.exe /Create /TN TernDriveOwnedQualification /SC ONSTART /RU SYSTEM /RL HIGHEST /TR "powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File C:\Windows\Setup\Scripts\qualification.ps1" /F > C:\Windows\Setup\Scripts\task-create.log 2>&1
start "TernDrive owned qualification" /b powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File C:\Windows\Setup\Scripts\qualification.ps1
exit /b 0
