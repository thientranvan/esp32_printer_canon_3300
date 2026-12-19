@echo off
setlocal DisableDelayedExpansion
set "ESP32_SUPPORT_FILE=%~f0"
set "ESP32_SUPPORT_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "ESP32_SUPPORT_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%ESP32_SUPPORT_PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $i=[Security.Principal.WindowsIdentity]::GetCurrent();$p=New-Object Security.Principal.WindowsPrincipal($i);if(!$p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){$c=Start-Process -FilePath $env:ComSpec -ArgumentList ('/d /c '+[char]34+[char]34+$env:ESP32_SUPPORT_FILE+[char]34+[char]34) -Verb RunAs -Wait -PassThru;exit $c.ExitCode};$s=Get-Content -LiteralPath $env:ESP32_SUPPORT_FILE -Raw;$marker='# POWERSHELL PAYLOAD';& ([scriptblock]::Create($s.Substring($s.LastIndexOf($marker)+$marker.Length)));Read-Host 'Press Enter to close';exit 0 } catch { Write-Host ('ERROR: '+$_.Exception.Message) -ForegroundColor Red;Read-Host 'Press Enter to close';exit 1 }"
exit /b %errorlevel%
# POWERSHELL PAYLOAD
$ErrorActionPreference='Stop'
Write-Host 'Windows SSH support - MacBook TVT'
Write-Host '1. Enable / repair support (default)'
Write-Host '2. Stop support'
Write-Host 'Only the configured support public key and IP can connect. No password login.'
$choice=Read-Host 'Choose 1 or 2'
if($choice -notin '','1','2'){throw 'Choose 1 or 2.'}
$supportSource=@'
param([string]$Token, [string]$StationIP, [string]$SupportIP, [string]$SupportPublicKey, [switch]$NoReport, [switch]$Disable)
# Run once in an elevated Windows PowerShell. Dedicated LAN-only support endpoint.
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Open PowerShell as administrator.' }
$root = Join-Path $env:ProgramData 'ESP32PrinterSupport'
$taskName = 'ESP32PrinterSupport'
if ($Disable) {
  $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  if ($task) { if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName }; Disable-ScheduledTask -TaskName $taskName | Out-Null }
  Get-NetFirewallRule -Name $taskName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
  Get-CimInstance Win32_Process -Filter "Name='sshd.exe'" | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root + '\',[StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { Stop-Process -Id $_.ProcessId -ErrorAction SilentlyContinue }
  Write-Host 'Support stopped. Printer installation and normal SSH service are unchanged.'
  return
}
if (!$StationIP -and !$Token) { $NoReport = $true }
if (!$NoReport) {
  if (!$StationIP) { $StationIP=Read-Host 'ESP IPv4 address' }
  $address=$null
  if ($StationIP -notmatch '^([0-9]{1,3}\.){3}[0-9]{1,3}$' -or ![Net.IPAddress]::TryParse($StationIP,[ref]$address) -or $address.AddressFamily -ne 'InterNetwork') { throw 'Invalid ESP IPv4 address.' }
  $StationIP=$address.ToString()
  if (!$Token) { $Token = Read-Host 'ESP report token (from authenticated ESP web page)' }
}
Write-Host 'ESP32 remote support v3 - portable SSH, no Windows Update'
$login = $identity.Name.ToLowerInvariant()
if ($env:USERDOMAIN -eq $env:COMPUTERNAME) { $login = $env:USERNAME.ToLowerInvariant() }
$saved = Join-Path $root 'support-settings.json'
$previous = $null
if (Test-Path -LiteralPath $saved) { try { $previous = Get-Content -LiteralPath $saved -Raw | ConvertFrom-Json } catch { Write-Warning 'Saved settings unreadable; enter support details again.' } }
# Import older installations without changing their host identity.
if (!$previous -and (Test-Path -LiteralPath (Join-Path $root 'authorized_keys'))) {
  $oldKey = Get-Content -LiteralPath (Join-Path $root 'authorized_keys') -Raw
  if ($oldKey -match '^from="([0-9.]+)"[^\r\n]* (ssh-ed25519 [A-Za-z0-9+/=]+)') { $previous = [pscustomobject]@{ip=$Matches[1];key=$Matches[2]} }
}
if (!$SupportIP -and $previous.ip) { $SupportIP = $previous.ip }
if (!$SupportPublicKey -and $previous.key) { $SupportPublicKey = $previous.key }
$macIP = if ($SupportIP) {$SupportIP} else {Read-Host 'Support computer IPv4 address'}
$macIP = $macIP.Trim()
$parsedIP = $null
if ($macIP -notmatch '^([0-9]{1,3}\.){3}[0-9]{1,3}$' -or ![Net.IPAddress]::TryParse($macIP, [ref]$parsedIP) -or $parsedIP.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or $parsedIP.GetAddressBytes()[0] -in 0,127 -or $parsedIP.GetAddressBytes()[0] -ge 224 -or $macIP -eq '255.255.255.255') { throw 'Invalid support IPv4 address.' }
$macIP = $parsedIP.ToString()
$publicKey = if ($SupportPublicKey) {$SupportPublicKey} else {Read-Host 'Support computer SSH public key (ssh-ed25519)'}
$publicKey = $publicKey.Trim()
if ($publicKey -match '[\r\n]' -or $publicKey -notmatch '^ssh-ed25519 [A-Za-z0-9+/]{68}={0,2}( [^\r\n]*)?$') { throw 'Invalid Ed25519 public key.' }
try { $keyBytes = [Convert]::FromBase64String(($publicKey -split ' ')[1]) } catch { throw 'Invalid Ed25519 public key.' }
if ($keyBytes.Length -ne 51 -or [BitConverter]::ToString($keyBytes,0,19) -ne '00-00-00-0B-73-73-68-2D-65-64-32-35-35-31-39-00-00-00-20') { throw 'Invalid Ed25519 public key.' }
$port = 22222
if (![Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Run 64-bit Windows PowerShell on an x64 Windows PC.' }
New-Item -ItemType Directory -Force -Path $root | Out-Null
& icacls.exe $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot secure support directory.' }
$archive = Join-Path $root 'OpenSSH-Win64.zip'
$expectedHash = 'b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957'
$download = 'https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64.zip'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
if (!(Test-Path $archive) -or (Get-FileHash $archive -Algorithm SHA256).Hash -ne $expectedHash) {
  Write-Host 'Downloading Microsoft OpenSSH portable (6 MB). Windows Update is not used.'
  Invoke-WebRequest -UseBasicParsing -Uri $download -OutFile ($archive + '.partial') -TimeoutSec 120
  if ((Get-FileHash ($archive + '.partial') -Algorithm SHA256).Hash -ne $expectedHash) { throw 'Download SHA256 mismatch. Nothing will be executed.' }
  Move-Item -LiteralPath ($archive + '.partial') -Destination $archive -Force
}
if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne $expectedHash) { throw 'Download SHA256 mismatch. Nothing will be executed.' }
# Versioned binaries can be reused without overwriting DLLs held by SSH sessions.
$package = Join-Path $root ('OpenSSH-' + $expectedHash.Substring(0,12))
$bin = Join-Path $package 'OpenSSH-Win64'
if (!(Test-Path -LiteralPath (Join-Path $bin 'sshd.exe')) -or !(Test-Path -LiteralPath (Join-Path $bin 'ssh-keygen.exe'))) {
  $package = Join-Path $root ('OpenSSH-' + $expectedHash.Substring(0,12) + '-' + [Guid]::NewGuid().ToString('N'))
  Expand-Archive -LiteralPath $archive -DestinationPath $package
  # Keep one verified package path stable for the next run.
  if (!(Test-Path -LiteralPath (Join-Path $root ('OpenSSH-' + $expectedHash.Substring(0,12))))) {
    $stable = Join-Path $root ('OpenSSH-' + $expectedHash.Substring(0,12))
    Move-Item -LiteralPath $package -Destination $stable
    $package = $stable
  }
  $bin = Join-Path $package 'OpenSSH-Win64'
}
Write-Host 'Download verified. Configuring LAN support.'
$sshd = Join-Path $bin 'sshd.exe'
$keygen = Join-Path $bin 'ssh-keygen.exe'
if (!(Test-Path $sshd)) { throw 'OpenSSH executable missing from verified archive.' }
# Unprivileged SSH children must be able to traverse to and execute public binaries.
& icacls.exe $root /grant:r '*S-1-5-32-545:RX' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot grant support directory traversal.' }
& icacls.exe $package /grant:r '*S-1-5-32-545:RX' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot grant SSH package traversal.' }
& icacls.exe $bin /grant:r '*S-1-5-32-545:(OI)(CI)RX' /T /Q | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot grant SSH program read/execute.' }
& icacls.exe $bin /setowner '*S-1-5-32-544' /T /Q | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot set SSH program ownership.' }
$testKey = Join-Path $root 'support-key-check.pub'
try {
  $publicKey | Set-Content -LiteralPath $testKey -Encoding ASCII
  & $keygen -lf $testKey | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'SSH public key validation failed.' }
} finally { Remove-Item -LiteralPath $testKey -ErrorAction SilentlyContinue }
# Dedicated host key; leave the normal SSH service and configuration untouched.
$hostKeyFile = Join-Path $root 'ssh_host_ed25519_key'
if (!(Test-Path $hostKeyFile)) {
  $start = New-Object Diagnostics.ProcessStartInfo
  $start.FileName = $keygen
  $start.Arguments = '-q -t ed25519 -N "" -f "' + $hostKeyFile + '"'
  $start.UseShellExecute = $false
  $process = [Diagnostics.Process]::Start($start)
  $process.WaitForExit()
  if ($process.ExitCode -ne 0) { throw 'Cannot create SSH host key.' }
}
# ssh-keygen may add an explicit creator ACE. sshd runs as SYSTEM, not that user.
& icacls.exe $hostKeyFile /reset | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot reset SSH host key permissions.' }
& icacls.exe $hostKeyFile /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot restrict SSH host key permissions.' }
& icacls.exe $hostKeyFile /setowner '*S-1-5-18' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot set SYSTEM owner on SSH host key.' }
if (!(Test-Path -LiteralPath ($hostKeyFile + '.pub'))) {
  $hostPublic = & $keygen -y -f $hostKeyFile
  if ($LASTEXITCODE -ne 0) { throw 'Cannot recover SSH host public key.' }
  $hostPublic | Set-Content -LiteralPath ($hostKeyFile + '.pub') -Encoding ASCII
}
$authorizedKeys = Join-Path $root 'authorized_keys'
('from="' + $macIP + '",no-agent-forwarding,no-port-forwarding,no-X11-forwarding ' + $publicKey) | Set-Content -Encoding ASCII $authorizedKeys
$config = Join-Path $root 'sshd_config'
$keyPath = $authorizedKeys.Replace('\','/')
$hostKey = $hostKeyFile.Replace('\','/')
@"
Port $port
AddressFamily inet
HostKey "$hostKey"
AuthorizedKeysFile "$keyPath"
AllowUsers $login
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
AllowTcpForwarding no
AllowAgentForwarding no
PermitTunnel no
StrictModes yes
LogLevel VERBOSE
Subsystem sftp internal-sftp
"@ | Set-Content -Encoding ASCII $config
& $sshd -t -f $config
if ($LASTEXITCODE -ne 0) { throw 'SSH configuration validation failed.' }
$existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existingTask -and $existingTask.State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName }
Get-NetFirewallRule -Name $taskName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -Name $taskName -DisplayName 'ESP32 printer support from Mac only' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $port -RemoteAddress $macIP -Program $sshd -Profile Any | Out-Null
# Win32 opens the log exclusively; re-executed session/auth processes need unique logs.
$action = New-ScheduledTaskAction -Execute $sshd -Argument "-D -f `"$config`" -E `"$root\sshd-%P-%p.log`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
$listening = $null
for ($i=0; $i -lt 10; $i++) {
  Start-Sleep -Seconds 1
  $listening = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).Path -eq $sshd }
  if ($listening) { break }
}
if (!$listening) {
  Stop-ScheduledTask -TaskName $taskName
  Disable-ScheduledTask -TaskName $taskName | Out-Null
  Remove-NetFirewallRule -Name $taskName
  Get-ChildItem "$root\sshd-*.log" | Sort-Object LastWriteTime -Descending | Select-Object -First 3 | ForEach-Object { Get-Content $_.FullName -Tail 30 -ErrorAction SilentlyContinue }
  throw 'Support SSH endpoint did not start.'
}
Write-Host "SSH support ready on TCP $port; allowed support computer: $macIP"
$addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.AddressState -eq 'Preferred' } | Select-Object -ExpandProperty IPAddress)
$fingerprint = & $keygen -lf "$hostKeyFile.pub"
$report = @{support=@{user=$login;addresses=$addresses;port=$port;host_key=(Get-Content "$hostKeyFile.pub" -Raw).Trim();fingerprint="$fingerprint"}} | ConvertTo-Json -Depth 5
$report | Set-Content -Encoding UTF8 "$root\connection.json"
@{ip=$macIP;key=$publicKey} | ConvertTo-Json | Set-Content -LiteralPath $saved -Encoding UTF8
if (!$NoReport) { try {
  Invoke-WebRequest -UseBasicParsing -Method Post -Uri "http://$StationIP/support/windows" -Body @{token=$Token;data=$report} | Out-Null
  Write-Host 'Remote support ready. Connection details uploaded to ESP.'
} catch {
  Write-Warning 'SSH is ready but upload failed. Send the connection details below.'
} }
Write-Host $report
Write-Host 'Disable access anytime (administrator): Stop-ScheduledTask -TaskName ESP32PrinterSupport; Disable-ScheduledTask -TaskName ESP32PrinterSupport; Remove-NetFirewallRule -Name ESP32PrinterSupport'
'@
$run=[scriptblock]::Create($supportSource)
if($choice -eq '2'){& $run -Disable;return}
$settings=Join-Path $env:ProgramData 'ESP32PrinterSupport\support-settings.json'
$defaultIP=''
if(Test-Path -LiteralPath $settings){try{$defaultIP=(Get-Content -LiteralPath $settings -Raw | ConvertFrom-Json).ip}catch{}}
$ip=Read-Host ('Support Mac IPv4 address'+$(if($defaultIP){' ['+$defaultIP+']'}else{''}))
if(!$ip){$ip=$defaultIP}
if(!$ip){throw 'Enter the IP of the support Mac, not this Windows PC or the printer.'}
& $run -NoReport -SupportIP $ip -SupportPublicKey 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPL3mTKNWgdKF6WLRaf8uZtW5WSgm1ayMxT2d4Yh9CJi'
