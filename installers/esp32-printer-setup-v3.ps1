#requires -RunAsAdministrator
param([string]$StationIP, [string]$PrinterName, [switch]$ResolvePending, [string]$CloudConfig, [switch]$AllStations, [string]$RemoteStationID, [switch]$SingleStation)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$knownStations=@(
 @{ip='192.168.1.199';id='esp32-98c377a136b0';name='Máy 1'},
 @{ip='192.168.1.200';id='esp32-1051db78a8fc';name='Máy 2'},
 @{ip='192.168.1.201';id='esp32-1051db786a34';name='Máy 3'}
)
if ($AllStations -or (!$RemoteStationID -and !$SingleStation)) {
 $failed=@()
 foreach ($station in $knownStations) {
  try {
   # Separate processes isolate Add-Type/native driver declarations for each station.
   & (Join-Path $PSHOME 'powershell.exe') -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -StationIP $station.ip -PrinterName $station.name -RemoteStationID $station.id
   if ($LASTEXITCODE -ne 0) {throw 'Station installation failed'}
  }
  catch {$failed+=$station.name;Write-Warning ($station.name+': installation incomplete; existing jobs were retained.')}
 }
 if ($failed.Count) {throw ('Installation incomplete: '+($failed -join ', '))}
 Write-Host 'Installed Máy 1, Máy 2, Máy 3. LAN preferred; cloud available from any network.'
 return
}
function Move-BridgePendingToArchive([string]$Folder) {
 $archive=Join-Path $Folder ('Archived\'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N'))
 $files=@(Get-ChildItem "$Folder\*.capt","$Folder\*.capt.progress" -File -ErrorAction SilentlyContinue)
 if (Test-Path "$Folder\pending.txt") { $files+=Get-Item "$Folder\pending.txt" }
 New-Item -ItemType Directory -Path $archive -Force | Out-Null
 $moved=@()
 try {
  foreach ($file in $files) { Move-Item -LiteralPath $file.FullName -Destination $archive -ErrorAction Stop; $moved+=$file.Name }
  [IO.File]::WriteAllText("$archive\reason.txt",'Operator discarded previous submission. Archived, not resent. Inspect physical printer separately.')
 } catch {
  foreach ($name in $moved) { Move-Item -LiteralPath (Join-Path $archive $name) -Destination $Folder -ErrorAction Stop }
  throw
 }
 return $archive
}
# End pending archive helper.
if (!$StationIP) { $StationIP=Read-Host 'ESP IP (for example 192.168.1.199)' }
$address=$null
if ($StationIP -notmatch '^([0-9]{1,3}\.){3}[0-9]{1,3}$' -or ![Net.IPAddress]::TryParse($StationIP,[ref]$address) -or $address.AddressFamily -ne 'InterNetwork') { throw 'Invalid ESP IPv4 address.' }
$StationIP=$address.ToString()
if ($RemoteStationID) {
 $known=@($knownStations | Where-Object {$_.id -ceq $RemoteStationID -and $_.ip -ceq $StationIP})
 if ($known.Count -ne 1) {throw 'Unknown remote station'}
 $profile=[pscustomobject]@{schema=1;model='LBP3300';id=$RemoteStationID;name=$known[0].name;ip=$StationIP;lan_metadata_version=1;lan_recovery_version=1}
} else {$profile=Invoke-RestMethod -Uri "http://$StationIP/setup/profile.json" -TimeoutSec 10}
if ($profile.schema -ne 1 -or $profile.model -ne 'LBP3300' -or $profile.id -notmatch '^esp32-[0-9a-f]{12}$' -or $profile.id -eq 'esp32-000000000000' -or $profile.ip -ne $StationIP) { throw 'Target is not a supported ESP32 printer station, or its IP differs.' }
$stationId=[string]$profile.id
$portName="ESP32_LOCAL_$stationId"
$stationQueues=@(Get-Printer | Where-Object { $_.PortName -eq $portName })
if (!$PrinterName) {
 $defaultName=if ($stationQueues.Count) { $stationQueues[0].Name } else { [string]$profile.name }
 $answer=Read-Host "Printer name [$defaultName]"
 $PrinterName=if ([string]::IsNullOrWhiteSpace($answer)) { $defaultName } else { $answer.Trim() }
}
if (!$PrinterName -or $PrinterName.Length -gt 64 -or $PrinterName -match '[\x00-\x1f\x7f\\/";]') { throw 'Printer name must contain 1..64 characters, without control characters, slash, quote or semicolon.' }
Write-Host "Station: $PrinterName / $stationId / $StationIP"
$root=Join-Path $env:ProgramData "ESP32Printer\Stations\$stationId"
$taskName="ESP32CaptBridge-$stationId"
$driverName='Canon LBP3300 ESP32 Render'
$portName="ESP32_LOCAL_$stationId"
$port=Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue
if ($port) { $localPort=[int]$port.PortNumber }
else {
 $used=@(Get-PrinterPort | ForEach-Object { $_.PortNumber }) + @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | ForEach-Object { $_.LocalPort })
 $localPort=19101..19200 | Where-Object { $_ -notin $used } | Select-Object -First 1
 if (!$localPort) { throw 'No free local bridge port in 19101..19200.' }
}
if ($localPort -lt 19101 -or $localPort -gt 19200) { throw 'Invalid existing station bridge port.' }
if (![Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Requires Windows 10/11 x64 and 64-bit Windows PowerShell as administrator. Windows ARM64 is not supported.' }
$nameConflict=Get-Printer -Name $printerName -ErrorAction SilentlyContinue
$existing=$stationQueues | Where-Object { $_.Name -eq $printerName } | Select-Object -First 1
if (!$existing) { $existing=$stationQueues | Select-Object -First 1 }
if ($nameConflict -and $nameConflict.PortName -ne $portName) { throw 'Printer name belongs to another station. Choose a different name; no queue was changed.' }
# Status UI runs in each user's desktop, separately from the SYSTEM bridge.
$statusRoot=Join-Path $env:ProgramData "ESP32PrinterStatus\$stationId"
New-Item -ItemType Directory -Force $statusRoot | Out-Null
& icacls.exe $statusRoot /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot secure status UI directory.' }
$statusSource=@'
param([Parameter(Mandatory=$true)][string]$Config)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$settings=Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
$created=$false
$mutex=New-Object Threading.Mutex($true,"Local\ESP32PrinterStatus-$($settings.id)",[ref]$created)
if (!$created) {exit}
function Get-DeviceView($s) {
 $title='Sẵn sàng';$detail='Máy in đang rảnh.';$kind='ready'
 if (!$s) {$title='Mất kết nối trạm in';$detail='Kiểm tra nguồn ESP và mạng LAN.';$kind='offline'}
 elseif (!$s.connected) {$title='Máy in chưa kết nối';$detail='Kiểm tra nguồn máy in và dây USB.';$kind='offline'}
 elseif (!$s.responsive -or !$s.capt.fresh) {$title='Chưa có trạng thái mới';$detail='Không thể xác nhận tiến trình máy in.';$kind='warning'}
 else {
  $errors=@()
  if ($s.capt.service_error) {$errors+="Canon $($s.capt.service_code) — lỗi máy in, cần kiểm tra / bảo dưỡng."}
  if ($s.capt.paper_jam) {$errors+='Kẹt giấy. Kiểm tra đường giấy.'}
  if ($s.capt.cover_open) {$errors+='Nắp máy in đang mở.'}
  if ($s.capt.paper_required) {$errors+='Kiểm tra giấy, khổ giấy và khay giấy đã chọn.'}
  if ($s.capt.toner_warning) {$errors+='Cảnh báo mực.'}
  if ($errors.Count) {$title=if ($s.capt.service_error) {"Canon $($s.capt.service_code)"} else {'Máy in cần xử lý'};$detail=$errors -join "`r`n";$kind=if ($s.capt.service_error -or $s.capt.paper_jam) {'error'} else {'warning'}}
  elseif ($s.job_control.state -eq 'waiting_printer') {$title='Đang chờ khôi phục';$detail='Xử lý lỗi, đóng nắp/nạp giấy; máy sẵn sàng sẽ tự tiếp tục.';$kind='warning'}
  elseif ($s.job_control.state -eq 'uncertain') {$title='Lệnh cần đối soát';$detail='Chưa rõ kết quả lệnh trước; không tự in lại.';$kind='warning'}
  elseif ($s.job_control.state -eq 'paused') {$title='Đã tạm dừng';$detail='Lệnh đang tạm dừng gửi.';$kind='warning'}
  elseif ($s.active) {$title='Đang in';$detail='Máy in đang xử lý lệnh.';$kind='busy'}
 }
 $j=$s.job_control
 $phases=@{cancelled='Đã hủy gửi';waiting_printer='Chờ máy in để tự in tiếp';printing='Đang in';paused='Đã tạm dừng';failed='Lệnh lỗi';uncertain='Chưa rõ kết quả';completed='Đã hoàn tất';resolved='Đã đối soát'}
 $progress=if (!$s) {'Mất kết nối — chưa có tiến trình mới'} elseif ($j.id -and $j.state -eq 'uncertain') {'Lệnh cần đối soát — chưa rõ kết quả in'} elseif (!$j.id -or (!$j.active -and $j.state -ne 'waiting_printer')) {'Trạm hiện không có lệnh đang chạy'} else {
  $phase=if ($phases.ContainsKey([string]$j.state)) {$phases[[string]$j.state]} else {$j.state}
  if ($j.total -gt 0) {"$phase · Đã ghi nhận $($j.completed) / $($j.total) mặt in"} else {"$phase · Chưa có tổng số mặt in"}
 }
 [pscustomobject]@{Title=$title;Detail=$detail;Kind=$kind;Progress=$progress}
}
# Native vector icon, shared visual design with the Mac Dock icon. No download.
Add-Type -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
public static class ESP32StatusIcon {
 [DllImport("shell32.dll", CharSet=CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
 [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr icon);
 static void Box(Graphics g, int x,int y,int w,int h,int r,Color color) {
  using(var p=new GraphicsPath()) using(var b=new SolidBrush(color)) {
   p.AddArc(x,y,r*2,r*2,180,90);p.AddArc(x+w-r*2,y,r*2,r*2,270,90);
   p.AddArc(x+w-r*2,y+h-r*2,r*2,r*2,0,90);p.AddArc(x,y+h-r*2,r*2,r*2,90,90);p.CloseFigure();g.FillPath(b,p);
  }
 }
 public static Icon Create() {
  using(var bitmap=new Bitmap(256,256)) {
   using(var g=Graphics.FromImage(bitmap)) {
    g.SmoothingMode=SmoothingMode.AntiAlias;
    Box(g,12,12,232,232,52,Color.FromArgb(8,107,97));
    Box(g,66,54,106,72,6,Color.FromArgb(224,245,245));
    Box(g,43,98,170,88,18,Color.FromArgb(173,217,222));
    Box(g,57,119,142,50,10,Color.FromArgb(23,56,71));
    Box(g,69,147,118,68,6,Color.White);
    Box(g,87,166,82,7,3,Color.FromArgb(148,184,191));Box(g,87,183,62,7,3,Color.FromArgb(148,184,191));
    using(var b=new SolidBrush(Color.FromArgb(66,227,163))) g.FillEllipse(b,182,104,10,10);
    using(var pen=new Pen(Color.White,5)) {pen.StartCap=pen.EndCap=LineCap.Round;g.DrawArc(pen,169,30,48,48,210,120);g.DrawArc(pen,179,40,28,28,210,120);}
    g.FillEllipse(Brushes.White,190,51,6,6);
   }
   IntPtr handle=bitmap.GetHicon();try {using(var icon=Icon.FromHandle(handle))return (Icon)icon.Clone();} finally {DestroyIcon(handle);}
  }
 }
}
"@ -ReferencedAssemblies System.Drawing
[void][ESP32StatusIcon]::SetCurrentProcessExplicitAppUserModelID("ESP32Printer.Status.$($settings.id)")
$appIcon=[ESP32StatusIcon]::Create()
$form=New-Object Windows.Forms.Form
$form.Icon=$appIcon
$form.Text="$($settings.name) — Canon LBP3300";$form.ClientSize=New-Object Drawing.Size(780,610)
$form.MinimumSize=$form.Size;$form.StartPosition='CenterScreen';$form.BackColor=[Drawing.Color]::FromArgb(242,245,250)
$form.Font=New-Object Drawing.Font('Segoe UI',10)
function Add-Label($value,$x,$y,$w,$h,$size=10) {
 $l=New-Object Windows.Forms.Label;$l.Text=$value;$l.SetBounds($x,$y,$w,$h);$l.Font=New-Object Drawing.Font('Segoe UI',$size);$form.Controls.Add($l);return $l
}
$heading=Add-Label $settings.name 26 18 720 34 20
$identity=Add-Label "Canon LBP3300  |  $($settings.ip)" 28 57 720 24
$card=New-Object Windows.Forms.Panel;$card.SetBounds(26,94,728,132);$card.BackColor=[Drawing.Color]::White;$form.Controls.Add($card)
$icon=New-Object Windows.Forms.Label;$icon.SetBounds(16,6,68,68);$icon.Font=New-Object Drawing.Font('Segoe UI Symbol',38);$icon.TextAlign='MiddleCenter';$icon.AccessibleName='Trạng thái máy in';$card.Controls.Add($icon)
$state=New-Object Windows.Forms.Label;$state.SetBounds(100,8,606,64);$state.TextAlign='MiddleLeft';$state.Font=New-Object Drawing.Font('Segoe UI',17,[Drawing.FontStyle]::Bold);$card.Controls.Add($state)
$message=New-Object Windows.Forms.Label;$message.SetBounds(102,80,596,44);$card.Controls.Add($message)
$progressText=Add-Label '' 28 240 720 24
$bar=New-Object Windows.Forms.ProgressBar;$bar.SetBounds(28,270,724,10);$form.Controls.Add($bar)
$queueTitle=Add-Label 'Hàng đợi Windows' 28 296 720 26 12
$list=New-Object Windows.Forms.ListView;$list.SetBounds(28,328,724,126);$list.View='Details';$list.FullRowSelect=$true
foreach ($column in @(@('ID',45),@('Tài liệu',315),@('Trạng thái',200),@('Trang spool',130))) {[void]$list.Columns.Add($column[0],$column[1])}
$form.Controls.Add($list)
$footer=Add-Label 'Đang kết nối…' 28 510 724 32 9
function Add-Button($caption,$x,$width,$action) {$b=New-Object Windows.Forms.Button;$b.Text=$caption;$b.SetBounds($x,556,$width,34);$b.FlatStyle='Flat';$b.BackColor=[Drawing.Color]::White;$b.add_Click($action);$form.Controls.Add($b)}
Add-Button 'Mở hàng đợi' 28 145 {Start-Process rundll32.exe -ArgumentList "printui.dll,PrintUIEntry /o /n `"$($settings.name)`""}
Add-Button 'Tùy chọn in' 185 145 {Start-Process rundll32.exe -ArgumentList "printui.dll,PrintUIEntry /e /n `"$($settings.name)`""}
Add-Button 'Quản lý trạm in' 342 165 {Start-Process "http://$($settings.ip)"}
Add-Button 'Ẩn cửa sổ' 607 145 {$form.Hide()}
function Control-LocalJob($action) {
 if ($list.SelectedItems.Count -ne 1) {return}
 $id=[int]$list.SelectedItems[0].Text
 if ($action -eq 'cancel' -and [Windows.Forms.MessageBox]::Show("Hủy lệnh #${id}? Trang đã gửi vào máy in vẫn có thể ra giấy. Nếu đang gửi dữ liệu, cần kiểm tra kết quả trước khi in lại.",'Hủy lệnh in','YesNo','Warning') -ne 'Yes') {return}
 try {
  switch ($action) {
   'pause' {Suspend-PrintJob -PrinterName $settings.name -ID $id -ErrorAction Stop}
   'resume' {Resume-PrintJob -PrinterName $settings.name -ID $id -ErrorAction Stop}
   'cancel' {Remove-PrintJob -PrinterName $settings.name -ID $id -ErrorAction Stop}
  }
  $script:nextPoll=[datetime]::MinValue
 } catch {[void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Không thực hiện được','OK','Error')}
}
$pause=New-Object Windows.Forms.Button;$pause.Text='Ⅱ Tạm dừng';$pause.SetBounds(28,466,145,34);$pause.Enabled=$false;$pause.add_Click({Control-LocalJob 'pause'});$form.Controls.Add($pause)
$resume=New-Object Windows.Forms.Button;$resume.Text='▶ Tiếp tục';$resume.SetBounds(185,466,145,34);$resume.Enabled=$false;$resume.add_Click({Control-LocalJob 'resume'});$form.Controls.Add($resume)
$cancel=New-Object Windows.Forms.Button;$cancel.Text='× Xóa lệnh';$cancel.SetBounds(342,466,145,34);$cancel.Enabled=$false;$cancel.add_Click({Control-LocalJob 'cancel'});$form.Controls.Add($cancel)
$list.add_SelectedIndexChanged({$selected=$list.SelectedItems.Count -eq 1;$pause.Enabled=$selected;$resume.Enabled=$selected;$cancel.Enabled=$selected})
function Show-Monitor {$form.Show();$form.WindowState='Normal';$form.Activate()}
$tray=New-Object Windows.Forms.NotifyIcon;$tray.Icon=$appIcon;$tray.Text='Canon LBP3300 — ESP32';$tray.Visible=$true
$tray.add_DoubleClick({Show-Monitor})
$menu=New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Mở trạng thái',$null,{Show-Monitor})
[void]$menu.Items.Add('Thoát theo dõi',$null,{$script:exitMonitor=$true;$form.Close();[Windows.Forms.Application]::ExitThread()})
$tray.ContextMenuStrip=$menu
$form.add_FormClosing({param($sender,$eventArgs) if (!$script:exitMonitor) {$eventArgs.Cancel=$true;$form.Hide()}})
$eventPath=Join-Path (Split-Path $Config) 'print-event.txt'
$script:lastEvent=if (Test-Path $eventPath) {[IO.File]::ReadAllText($eventPath)} else {''}
$script:lastSignal='';$script:lastJobs='';$script:nextPoll=[datetime]::MinValue;$script:download=$null;$script:client=$null
$timer=New-Object Windows.Forms.Timer;$timer.Interval=250
$timer.add_Tick({
 try {
  if (Test-Path $eventPath) {
   try {$eventId=[IO.File]::ReadAllText($eventPath);if ($eventId -and $eventId -ne $script:lastEvent) {$script:lastEvent=$eventId;Show-Monitor}} catch {}
  }
  if ($script:download -and ($script:download.IsCompleted -or ((Get-Date)-$script:requestStart).TotalSeconds -ge 2)) {
   $s=$null
   try {if ($script:download.IsCompleted) {$s=$script:download.GetAwaiter().GetResult() | ConvertFrom-Json}} catch {}
   $script:client.CancelAsync();$script:client.Dispose();$script:download=$null
   if (!$s) {
    try {$cached=Get-Item -LiteralPath (Join-Path (Split-Path $Config) 'cloud-state.json');if (((Get-Date).ToUniversalTime()-$cached.LastWriteTimeUtc).TotalSeconds -lt 10) {$s=Get-Content -LiteralPath $cached.FullName -Raw | ConvertFrom-Json}} catch {}
   }
   $view=Get-DeviceView $s
   $state.Text=$view.Title;$message.Text=$view.Detail;$progressText.Text=$view.Progress
   $state.ForeColor=switch ($view.Kind) {'error' {[Drawing.Color]::FromArgb(185,45,45)} 'warning' {[Drawing.Color]::FromArgb(133,84,0)} 'offline' {[Drawing.Color]::DimGray} 'busy' {[Drawing.Color]::FromArgb(23,84,161)} default {[Drawing.Color]::FromArgb(26,110,85)}}
   $icon.ForeColor=$state.ForeColor
   $icon.Text=switch ($view.Kind) {'ready' {[string][char]0x2713} 'busy' {[string][char]0x21BB} 'warning' {[string][char]0x26A0} 'error' {[string][char]0x2715} default {[string][char]0x2298}}
   $bar.Style='Continuous';$bar.Value=0
   if ($s.job_control.active -and $s.job_control.total -gt 0) {$bar.Value=[int][Math]::Max(0,[Math]::Min(100,100.0*$s.job_control.completed/$s.job_control.total))}
   elseif ($s.job_control.active) {$bar.Style='Marquee'}
   $signal=if ($view.Kind -in @('error','warning','offline')) {$view.Title+$view.Detail} else {''}
   if ($signal -and $signal -ne $script:lastSignal -and $script:hasLocalJobs) {Show-Monitor};$script:lastSignal=$signal
   $footer.Text="Cập nhật $(Get-Date -Format HH:mm:ss) | Bộ đếm tính theo mặt in; spool không xác nhận giấy đã ra."
  }
  if (!$script:download -and (Get-Date) -ge $script:nextPoll) {
   $settings=Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
   $heading.Text=$settings.name;$identity.Text="Canon LBP3300  |  $($settings.ip)"
   $jobs=@(Get-PrintJob -PrinterName $settings.name -ErrorAction SilentlyContinue)
   $script:hasLocalJobs=$jobs.Count -gt 0
   $key=($jobs | ForEach-Object {$_.ID}) -join ','
   if ($key -and $key -ne $script:lastJobs) {Show-Monitor};$script:lastJobs=$key
   $queueTitle.Text="Hàng đợi Windows — $($jobs.Count) lệnh"
   $selectedId=if ($list.SelectedItems.Count -eq 1) {$list.SelectedItems[0].Text} else {''}
   $list.BeginUpdate();$list.Items.Clear()
   foreach ($job in $jobs) {
    $item=New-Object Windows.Forms.ListViewItem([string]$job.ID)
    [void]$item.SubItems.Add([string]$job.DocumentName);[void]$item.SubItems.Add([string]$job.JobStatus)
    [void]$item.SubItems.Add("$($job.PagesPrinted) / $($job.TotalPages)");[void]$list.Items.Add($item);if ($item.Text -eq $selectedId) {$item.Selected=$true}
   }
   $list.EndUpdate()
   $script:client=New-Object Net.WebClient;$script:client.Encoding=[Text.Encoding]::UTF8;$script:client.Proxy=$null
   $script:requestStart=Get-Date;$script:download=$script:client.DownloadStringTaskAsync("http://$($settings.ip)/printer/status")
   $script:nextPoll=(Get-Date).AddSeconds(1)
  }
 } catch {$footer.Text="Không đọc được trạng thái: $($_.Exception.Message)"}
})
$timer.Start()
try {[Windows.Forms.Application]::Run()} finally {$timer.Dispose();if ($script:client) {$script:client.CancelAsync();$script:client.Dispose()};$tray.Dispose();$appIcon.Dispose();$mutex.Dispose()}

'@
[IO.File]::WriteAllText("$statusRoot\status.ps1",$statusSource,[Text.UTF8Encoding]::new($true))
@{id=$stationId;ip=$StationIP;name=$(if ($existing) {$existing.Name} else {$PrinterName})} | ConvertTo-Json | Set-Content -Encoding UTF8 "$statusRoot\station.json"
Add-Type -AssemblyName System.Drawing
$iconCode=[regex]::Match($statusSource,'(?s)Add-Type -TypeDefinition @"\r?\n(.*?)\r?\n"@ -ReferencedAssemblies System.Drawing').Groups[1].Value
if (!$iconCode) {throw 'Status icon source missing'}
if (-not ('ESP32StatusIcon' -as [type])) {Add-Type -TypeDefinition $iconCode -ReferencedAssemblies System.Drawing}
$desktopIcon=[ESP32StatusIcon]::Create()
$iconFile=[IO.File]::Create("$statusRoot\printer.ico")
try {$desktopIcon.Save($iconFile)} finally {$iconFile.Dispose();$desktopIcon.Dispose()}
$shell=New-Object -ComObject WScript.Shell
foreach ($folder in @([Environment]::GetFolderPath('CommonStartup'),[Environment]::GetFolderPath('CommonPrograms'))) {
 $shortcut=$shell.CreateShortcut((Join-Path $folder "ESP32-$stationId.lnk"))
 $shortcut.TargetPath="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
 $shortcut.Arguments="-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$statusRoot\status.ps1`" -Config `"$statusRoot\station.json`""
 $shortcut.Description="ESP32 printer status: $PrinterName"
 $shortcut.IconLocation="$statusRoot\printer.ico,0"
 $shortcut.Save()
}
$uiUser=[Security.Principal.WindowsIdentity]::GetCurrent().Name
$uiAction=New-ScheduledTaskAction -Execute $shortcut.TargetPath -Argument $shortcut.Arguments
$uiPrincipal=New-ScheduledTaskPrincipal -UserId $uiUser -LogonType Interactive -RunLevel Limited
$uiSettings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName "ESP32PrinterStatus-$stationId" -Action $uiAction -Principal $uiPrincipal -Settings $uiSettings -Force | Out-Null
# Load the upgraded monitor; target only this station's script.
Stop-ScheduledTask -TaskName "ESP32PrinterStatus-$stationId" -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object {
 $_.ProcessId -ne $PID -and $_.CommandLine -like "*status.ps1*" -and $_.CommandLine -like "*$statusRoot*"
} | ForEach-Object {Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Wait-Process -Id $_.ProcessId -ErrorAction SilentlyContinue}
Start-Sleep -Milliseconds 500
Start-ScheduledTask -TaskName "ESP32PrinterStatus-$stationId"

# A stopped bridge accepts no data: queued jobs wait in the spooler for the new bridge.
$bridgeNote=Get-Content "$root\status.txt" -Raw -ErrorAction SilentlyContinue
$bridgeStopped=$existing -and $bridgeNote -match '\bSTOPPED:' -and !(Get-NetTCPConnection -LocalPort $localPort -State Listen -ErrorAction SilentlyContinue)
if (!$bridgeStopped -and @(Get-Printer | Where-Object { $_.PortName -eq $portName -and $_.JobCount -ne 0 }).Count) { throw 'Status window installed. Print queue is not empty. Resolve existing jobs first; no jobs were deleted.' }
# An old cloud receipt and its capture are settled by the new bridge with the
# server (ended: archived, never resent; running: waits). Not a blocker.
$cloudCapture=if (Test-Path "$root\cloud-job.txt") {@((Get-Content -LiteralPath "$root\cloud-job.txt" -Raw) -split "`n")[2]} else {$null}
$unresolved=(Test-Path "$root\pending.txt") -or @(Get-ChildItem "$root\*.capt" -ErrorAction SilentlyContinue | Where-Object { $_.Name -cne $cloudCapture }).Count -gt 0
if ($unresolved) {
 $note=Get-Content "$root\status.txt" -Raw -ErrorAction SilentlyContinue
 if (!$existing -or $note -notmatch '\bSTOPPED:') { throw 'Bridge has an unresolved/active capture. Wait until it stops before upgrading; no data was changed.' }
 if ($ResolvePending) {
  $archived=Move-BridgePendingToArchive $root
  $unresolved=$false
  Write-Host "Previous job archived without reprinting: $archived"
 } else { Write-Warning 'Updating stopped bridge only. Printing stays blocked. Use -ResolvePending to archive the old job without reprinting and reopen the bridge.' }
}
$port=Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue
if ($port -and ($port.PrinterHostAddress -ne '127.0.0.1' -or $port.PortNumber -ne $localPort)) { throw 'Existing bridge port has conflicting settings.' }
$listener=Get-NetTCPConnection -LocalPort $localPort -State Listen -ErrorAction SilentlyContinue
foreach ($connection in $listener) {
 if ((Get-Process -Id $connection.OwningProcess).Path -ne "$root\bridge.exe") { throw 'Selected local port is used by another program.' }
}
New-Item -ItemType Directory -Force $root | Out-Null
& icacls.exe $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot secure bridge directory.' }
# Canon driver stays on Canon CDN; no driver binary is redistributed by this repo.
function Install-CanonDriver {
 $url='https://gdlp01.c-wss.com/gds/4/0100002764/04/LBP3300_R150_V330_W64_uk_EN_2.exe'
 $sha256='480956b6175404f4b330f70f258b3c208a60dfacdf313ec2507cb87ed604bcfd'
 $cache=Join-Path $root 'DriverCache';New-Item -ItemType Directory -Force $cache | Out-Null
 $archive=Join-Path $cache 'canon.exe'
 if (!(Test-Path $archive) -or (Get-FileHash $archive -Algorithm SHA256).Hash -ne $sha256) {
  Write-Host 'Downloading official Canon CAPT 3.30 x64 (12 MB); this can take a few minutes.'
  Write-Host 'Canon information/license: https://vn.canon/en/support/0100276401'
  [Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $partial=$archive+'.partial'
  Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $partial -TimeoutSec 180
  if ((Get-FileHash $partial -Algorithm SHA256).Hash -ne $sha256) { throw 'Canon download SHA-256 mismatch. Nothing was executed or installed.' }
  Move-Item -Force $partial $archive
 }
 $signature=Get-AuthenticodeSignature $archive
 if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Canon') { throw 'Canon Authenticode signature is not trusted. Driver was not installed.' }
 $unpacked=Join-Path $cache ([Guid]::NewGuid().ToString())
 try {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [IO.Compression.ZipFile]::ExtractToDirectory($archive,$unpacked)
  $inf=Join-Path $unpacked 'Driver\CNAB5STD.INF'
  if (!(Test-Path $inf)) { throw 'Canon package is missing the LBP3300 INF.' }
  Write-Host 'Staging signed Canon driver in Windows Driver Store...'
  & "$env:windir\System32\pnputil.exe" /add-driver $inf | Out-Host
  if ($LASTEXITCODE -eq 3010) { throw 'Windows requires a restart. Restart and run this installer again.' }
  if ($LASTEXITCODE -ne 0) { throw "Canon driver staging failed: $LASTEXITCODE. No signing/security policy was changed." }
  $package=Get-WindowsDriver -Online -All | Where-Object {
   [IO.Path]::GetFileName($_.OriginalFileName) -ieq 'CNAB5STD.INF' -and $_.ProviderName -eq 'Canon' -and [string]$_.Version -eq '3.30.0.0'
  } | Select-Object -First 1
  if (!$package) { throw 'Signed Canon package was not found in Driver Store.' }
  Write-Host 'Registering Canon LBP3300 renderer...'
  Add-PrinterDriver -Name 'Canon LBP3300' -InfPath $package.OriginalFileName
 } finally {
  if (Test-Path $unpacked) { Remove-Item -LiteralPath $unpacked -Recurse -Force }
 }
 $driver=Get-CimInstance Win32_PrinterDriver | Where-Object Name -eq 'Canon LBP3300,3,Windows x64'
 if (!$driver) { throw 'Canon driver registration failed. Check Windows PrintService logs.' }
 return $driver
}
$source=Get-CimInstance Win32_PrinterDriver | Where-Object Name -eq 'Canon LBP3300,3,Windows x64'
if (!$source) { $source=Install-CanonDriver }
else { Write-Host 'Canon LBP3300 driver already installed; no driver download needed.' }
$sourceCode=@'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Collections.Generic;
using System.Threading;
using System.Diagnostics;

// ponytail: LBP3300 Windows CAPT wrapper, A4/cassette 1, 100 pages/20 MiB.
// Extend only after capturing and testing another model/paper/duplex format.
public static class Esp32CaptBridge {
 const int Limit = 20 * 1024 * 1024;
 static readonly string Root = Path.GetDirectoryName(System.Reflection.Assembly.GetExecutingAssembly().Location);
 static readonly string Pending = Path.Combine(Root, "pending.txt");
 sealed class Page { public byte[] Parameters; public List<byte[]> Bands = new List<byte[]>(); }
 sealed class Job { public List<Page> Pages = new List<Page>(); public int Copies = 1; public bool Collate = true; public int Duplex = 1; }
 static ushort U16(byte[] b, int p) { return BitConverter.ToUInt16(b,p); }
 static uint U32(byte[] b, int p) { return BitConverter.ToUInt32(b,p); }
 static void Put16(byte[] b, int p, int n) { Buffer.BlockCopy(BitConverter.GetBytes((ushort)n),0,b,p,2); }
 static void Put32(byte[] b, int p, uint n) { Buffer.BlockCopy(BitConverter.GetBytes(n),0,b,p,4); }
 static void Need(bool ok, string message) { if (!ok) throw new InvalidDataException(message); }
 static byte[] Packet(int op, byte[] data) {
  if(data==null) data=new byte[0];
  Need(data.Length<=65531,"Packet too large");
  byte[] b=new byte[data.Length+4]; Put16(b,0,op); Put16(b,2,b.Length); Buffer.BlockCopy(data,0,b,4,data.Length); return b;
 }
 static byte[] ReadExact(Stream s,int n) {
  byte[] b=new byte[n];int p=0;
  while(p<n){int k=s.Read(b,p,n-p);if(k==0) throw new EndOfStreamException("Connection closed; do not resend blindly");p+=k;}
  return b;
 }
 static byte[] Part(byte[] b,int p,int n) { byte[] d=new byte[n];Buffer.BlockCopy(b,p,d,0,n);return d; }
 static byte[] Next(byte[] b,ref int p,out int op) {
  Need(p+4<=b.Length,"Truncated job header");op=U16(b,p);long n=U16(b,p+2);int h=4;
  if(op==0x8200){Need(p+8<=b.Length,"Truncated raster header");n=U32(b,p+4);h=8;}
  Need(n>=h && n<=b.Length-p,"Invalid packet length");byte[] data=Part(b,p+h,(int)n-h);p+=(int)n;return data;
 }
 static Job Parse(byte[] b) {
  Need(b.Length<=Limit,"Job exceeds 20 MiB");int p=0,op;byte[] d=Next(b,ref p,out op);
  Need(op==1 && d.Length==36 && U32(d,0)==0xFADEDACE,"Unsupported Windows Canon wrapper");
  Job job=new Job();
  job.Copies=(int)U32(d,4);Need(job.Copies>=1 && job.Copies<=99,"Copies must be 1..99");
  Need(U32(d,8)<=1,"Unsupported collation metadata");job.Collate=U32(d,8)==1;
  job.Duplex=(int)U32(d,12);Need(job.Duplex>=1 && job.Duplex<=3,"Unsupported duplex mode");
  d=Next(b,ref p,out op);
  while(true){
   Need(op==2 && d.Length==108 && U32(d,0)==9,"Only A4 paper is supported");
   Page page=new Page();MemoryStream parameters=new MemoryStream();
   d=Next(b,ref p,out op);Need(op==0xD0A0 && d.Length==40 && U16(d,2)==0x2A94,"LBP3300 parameters required");
   int shift=d[13];Need((U16(d,30)>>(shift&15))==2480 && (U16(d,32)>>(shift>>4))==3507,"Only A4 600 dpi geometry is supported");
   Need(d[4]==0 || d[4]==2,"Unsupported paper kind");d[4]=2;d[36]=1;
   byte[] packet=Packet(op,d);parameters.Write(packet,0,packet.Length);
   d=Next(b,ref p,out op);Need(op==0xD0A4 && d.Length==8,"Missing compression parameters");packet=Packet(op,d);parameters.Write(packet,0,packet.Length);
   d=Next(b,ref p,out op);Need(op==0xD0A1 && d.Length==0,"Missing raster start");packet=Packet(op,d);parameters.Write(packet,0,packet.Length);
   d=Next(b,ref p,out op);
   while(op==0x8200){Need(d.Length>0,"Empty raster band");page.Bands.Add(d);d=Next(b,ref p,out op);}
   Need(page.Bands.Count>0 && op==0xC0A4 && d.Length==0,"Missing raster end");
   d=Next(b,ref p,out op);Need(op==0xD0A2 && d.Length==0,"Missing page end");packet=Packet(op,d);parameters.Write(packet,0,packet.Length);
   page.Parameters=parameters.ToArray();parameters.Dispose();
   d=Next(b,ref p,out op);Need(op==4 && d.Length==4,"Missing page trailer");job.Pages.Add(page);Need(job.Pages.Count<=100,"Maximum 100 pages");
   d=Next(b,ref p,out op);if(op==3){Need(d.Length==0 && p==b.Length,"Invalid job end");return job;}
  }
 }
 static byte[] Command(Stream s,int op,byte[] data,bool reply) {
  byte[] b=Packet(op,data);s.Write(b,0,b.Length);if(!reply)return new byte[0];
  b=ReadExact(s,4);Need(U16(b,0)==op && U16(b,2)>=4 && U16(b,2)<=4096,"Invalid CAPT reply");return ReadExact(s,U16(b,2)-4);
 }
 static byte[] Ack(Stream s,int op,byte[] data) { byte[] b=Command(s,op,data,true);Need(b.Length>=2 && (b[0]&128)==0,"Printer rejected "+op.ToString("X4"));return b; }
 static string activeJobId;static bool statusWaited;
 static ushort[] Status(Stream s) {
  bool blocked=false;
  while(true){
  byte[] b=Ack(s,0xA0A8,null);Need(b.Length>=36,"Truncated printer status");
  if((b[2]&8)!=0){byte[] e=Ack(s,0xA2A2,null);string code=e.Length>=8&&e[1]>0?"E"+U16(e,4).ToString("X3")+" "+U16(e,6).ToString("X4"):"service fault";
   Note("Canon "+code+"; chờ xử lý lỗi máy in");}
  bool fault=(b[2]&8)!=0 || (U16(b,12)&(0x100|0x4000))!=0 || (U16(b,8)&0x4000)!=0;
  if(fault){
   blocked=true;
   if(activeJobId!=null && !(s is TestPrinter) && ControlSnapshot(activeJobId).Contains("\"request\":\"cancel_requested\""))throw new IOException("Operator cancelled submission; buffered sheets may still print.");
   Thread.Sleep(250);continue;
  }
  if(blocked)statusWaited=true;
  return new ushort[]{U16(b,14),U16(b,16),U16(b,18),U16(b,20)};
  }
 }
 static byte[] Info(int id,int stage,int page) {
  byte[] b=new byte[72];DateTime t=DateTime.Now;Put32(b,4,(uint)page);b[16]=(byte)stage;b[17]=1;Put16(b,18,id);Put16(b,20,65116);Put16(b,22,65116);Put16(b,24,t.Year);
  b[26]=(byte)(t.Month-1);b[27]=(byte)t.Day;b[28]=(byte)t.Hour;b[29]=(byte)t.Minute;b[30]=(byte)t.Second;b[31]=1;return b;
 }
 [System.Runtime.Serialization.DataContract] sealed class LanProfile {
  [System.Runtime.Serialization.DataMember] public int schema=0;
  [System.Runtime.Serialization.DataMember] public string id=null;
  [System.Runtime.Serialization.DataMember] public string model=null;
 }
 static void VerifyLanStation(){
  var r=(HttpWebRequest)WebRequest.Create("http://__STATION_IP__/setup/profile.json");
  r.Proxy=null;r.AllowAutoRedirect=false;r.Timeout=1500;r.ReadWriteTimeout=1500;
  using(var response=(HttpWebResponse)r.GetResponse())using(var input=response.GetResponseStream())using(var data=new MemoryStream()){
   byte[] buffer=new byte[1024];int n;
   while((n=input.Read(buffer,0,buffer.Length))>0){data.Write(buffer,0,n);Need(data.Length<=4096,"LAN profile too large");}
   var p=CloudJson<LanProfile>(data.ToArray());Need(p!=null&&p.schema==1&&p.id=="__STATION_ID__"&&p.model=="LBP3300","Wrong LAN station; cloud required");
  }
 }
 static TcpClient Connect() {
  VerifyLanStation();
  TcpClient c=new TcpClient();try{
   IAsyncResult a=c.BeginConnect("__STATION_IP__",9100,null,null);
   using(a.AsyncWaitHandle){if(!a.AsyncWaitHandle.WaitOne(5000))throw new TimeoutException("ESP not reachable");c.EndConnect(a);}
   c.NoDelay=true;c.ReceiveTimeout=70000;c.SendTimeout=70000;return c;
  }catch{c.Close();throw;}
 }
 static List<Page> Plan(Job job) {
  List<Page> result=new List<Page>();int step=job.Duplex==1?1:2;
  for(int group=0;group<(job.Collate?job.Copies:1);group++)
   for(int i=0;i<job.Pages.Count;i+=step)
    for(int copy=0;copy<(job.Collate?1:job.Copies);copy++){
     bool paired=step==2 && i+1<job.Pages.Count;
     // CAPT duplex engine consumes back image before front image.
     for(int side=0;side<(paired?2:1);side++){
      Page original=job.Pages[paired && side==0?i+1:i];
      Page page=new Page();page.Parameters=(byte[])original.Parameters.Clone();page.Bands=original.Bands;
      page.Parameters[9]=(byte)((page.Parameters[9]&~6)|(paired?(side==0?4:2):0));
      result.Add(page);
     }
    }
  return result;
 }
 // ponytail: two decoded pages ahead of engine start; validate before enlarging window.
 static string ControlSnapshot(string jobId) {
   HttpWebRequest request=(HttpWebRequest)WebRequest.Create("http://__STATION_IP__/printer/status");request.Proxy=null;request.Timeout=1200;request.ReadWriteTimeout=1200;
   string json;using(WebResponse response=request.GetResponse())using(StreamReader reader=new StreamReader(response.GetResponseStream())){char[] data=new char[8193];int n=0,k;while(n<data.Length && (k=reader.Read(data,n,data.Length-n))>0)n+=k;Need(n<=8192,"Job control response too large");json=new string(data,0,n);}
   Need(json.Contains("\"id\":\""+jobId+"\""),"Active job identity changed; result uncertain");
   return json;
 }
 static void CheckControl(Stream s,string jobId) {
  if(jobId==null || s is TestPrinter)return;
  bool paused=false;
  while(true){
   string json=ControlSnapshot(jobId);
   if(json.Contains("\"request\":\"cancel_requested\""))throw new IOException("Operator cancelled submission; buffered pages may still print. Inspect before retry.");
   if(json.Contains("\"request\":\"resume_requested\"")){Ack(s,0xF003,new byte[]{2});return;}
   if(!json.Contains("\"request\":\"pause_requested\""))return;
   if(!paused){Ack(s,0xF003,new byte[]{1});paused=true;}
   Status(s);Thread.Sleep(250);
  }
 }
 static void PrintJob(Stream s,Job job,Action<int,string> progress,string jobId=null) {
  activeJobId=jobId;statusWaited=false;
  if(jobId!=null){Ack(s,0xF002,System.Text.Encoding.UTF8.GetBytes(jobId));
   if(__METADATA_SUPPORTED__){string host=Environment.MachineName;while(System.Text.Encoding.UTF8.GetByteCount(host)>96)host=host.Substring(0,host.Length-1);
   host=host.Replace("\\","\\\\").Replace("\"","\\\"");
   Ack(s,0xF004,System.Text.Encoding.UTF8.GetBytes("{\"title\":\"\",\"client_name\":\""+host+"\",\"client_os\":\"windows\"}"));}}
  List<Page> plan=Plan(job);int resumeBase=0;
  if(__RECOVERY_SUPPORTED__ && jobId!=null){
   byte[] flags=new byte[plan.Count];for(int i=0;i<flags.Length;i++)flags[i]=(byte)(plan[i].Parameters[9]&6);
   byte[] checkpoint=Ack(s,0xF005,flags);Need(checkpoint.Length==6,"Invalid ESP recovery checkpoint");
   uint offset=U32(checkpoint,2);if(offset==UInt32.MaxValue-2){progress(plan.Count,"Completed");return;}if(offset==UInt32.MaxValue-1)throw new IOException("Operator cancelled submission; inspect buffered sheets.");if(offset==UInt32.MaxValue)throw new IOException("RECOVERY_WAIT: waiting for printer restart / ready");
   Need(offset<=(uint)plan.Count,"Invalid recovery offset");resumeBase=(int)offset;
  }
  Ack(s,0xF001,BitConverter.GetBytes(plan.Count));
  plan.RemoveRange(0,resumeBase);
  byte[] model=Ack(s,0xA1A1,null);Need(model.Length>=4 && U16(model,2)==0x2A94,"Wrong printer model");
  ushort[] counters=Status(s);Need(counters[0]==counters[1] && counters[0]==counters[2] && counters[0]==counters[3],"Printer has an unresolved page");
  progress(0,"Starting job");
  Ack(s,0xA3A2,null);byte[] reservation=new byte[8];Put16(reservation,2,30);byte[] r=Ack(s,0xA2A0,reservation);Need(r.Length==4,"Invalid reservation");int id=U16(r,2);
  Ack(s,0xE1A1,Info(id,1,0));Ack(s,0xE0A3,null);Ack(s,0xE0A2,null);Ack(s,0xE0A4,null);
  byte[] init=new byte[16];Put32(init,0,0xADEADBEE);Ack(s,0xE0A5,init);
  int total=plan.Count;
  for(int number=1;number<=total;number++){
   CheckControl(s,jobId);
   // Bound decoded pages ahead of engine start, not sheets awaiting output.
   Stopwatch timer=Stopwatch.StartNew();
   while(number>2){counters=Status(s);if(statusWaited){timer.Restart();statusWaited=false;}if(counters[1]>=number-2)break;if(timer.Elapsed.TotalSeconds>60)throw new IOException("Page completion uncertain; inspect printer before retry");Thread.Sleep(200);}
   CheckControl(s,jobId);
   Page page=plan[number-1];
   byte[] source=new byte[]{2,1,0xB0,9,0xB3,13,1,(byte)(page.Parameters[9]&8)};r=Ack(s,0xE1A9,source);Need(r.Length==2 && r[0]==0 && r[1]==1,"A4 cassette 1 unavailable");
   byte[] parameters=(byte[])page.Parameters.Clone();parameters[10]=1;Command(s,0xD0A9,parameters,false);
   foreach(byte[] band in page.Bands)for(int p=0;p<band.Length;p+=4092)Command(s,0xC0A0,Part(band,p,Math.Min(4092,band.Length-p)),false);
   Command(s,0xC0A4,null,false);progress(number,"Raster sent");timer.Restart();
   while(true){counters=Status(s);if(statusWaited){timer.Restart();statusWaited=false;}if(counters[0]>=number)break;if(timer.Elapsed.TotalSeconds>20)throw new IOException("Page decode timeout; outcome uncertain");Thread.Sleep(200);}
   Need(counters[0]==number,"Unexpected decoded page count; inspect printer before retry");
   CheckControl(s,jobId);
   Ack(s,0xE1A1,Info(id,2,number));byte[] pageNumber=new byte[2];Put16(pageNumber,0,number);Ack(s,0xE0A7,pageNumber);Ack(s,0xE1A1,Info(id,6,number));
   progress(number,"Submitted");
  }
  Stopwatch completion=Stopwatch.StartNew();
  int lastCompleted=-1;
  while(true){counters=Status(s);if(statusWaited){completion.Restart();statusWaited=false;}if(counters[3]!=lastCompleted){progress(counters[3],"Printer completed");lastCompleted=counters[3];}if(counters[3]>=total)break;if(completion.Elapsed.TotalSeconds>60)throw new IOException("Job completion uncertain; inspect printer before retry");Thread.Sleep(200);}
  Ack(s,0xE1A1,Info(id,4,total));byte[] release=new byte[2];Put16(release,0,id);Ack(s,0xE0A9,release);
  progress(total,"Completed");
 }
 [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
 struct PrinterDefaults { public IntPtr DataType,DevMode; public uint Access; }
 [System.Runtime.InteropServices.DllImport("winspool.drv",EntryPoint="OpenPrinterW",CharSet=System.Runtime.InteropServices.CharSet.Unicode,SetLastError=true)]
 static extern bool OpenPrinter(string name,out IntPtr handle,ref PrinterDefaults defaults);
 [System.Runtime.InteropServices.DllImport("winspool.drv",EntryPoint="SetPrinterW",SetLastError=true)]
 static extern bool SetPrinter(IntPtr handle,uint level,ref uint status,uint command);
 [System.Runtime.InteropServices.DllImport("winspool.drv",EntryPoint="GetPrinterW",SetLastError=true)]
 static extern bool GetPrinter(IntPtr handle,uint level,IntPtr data,uint size,out uint needed);
 [System.Runtime.InteropServices.DllImport("winspool.drv")] static extern bool ClosePrinter(IntPtr handle);
 static bool Flag(string json,string key){return System.Text.RegularExpressions.Regex.IsMatch(json,"\\\""+key+"\\\"\\s*:\\s*true");}
 static bool monitorStarted=false;

 static string ReadStatus(){
  HttpWebRequest r=(HttpWebRequest)WebRequest.Create("http://__STATION_IP__/printer/status");r.Proxy=null;r.Timeout=2000;r.ReadWriteTimeout=2000;
  try{VerifyLanStation();return ReadStatusResponse(r);}catch(Exception){
   CloudConfig c=ReadCloud();if(c==null)throw;
   ServicePointManager.SecurityProtocol|=SecurityProtocolType.Tls12;
   r=(HttpWebRequest)WebRequest.Create("https://quanly.lophocbinhminh.com/api/print/v1/client/stations/"+c.station_id+"/status");
   r.Headers["Authorization"]="Bearer "+c.token;r.AllowAutoRedirect=false;r.Timeout=5000;r.ReadWriteTimeout=5000;
   return ReadStatusResponse(r);
  }
 }
 static string ReadStatusResponse(HttpWebRequest r){
  using(var response=(HttpWebResponse)r.GetResponse())using(Stream input=response.GetResponseStream())using(MemoryStream data=new MemoryStream()){
   Need(response.StatusCode==HttpStatusCode.OK,"Invalid printer status response");byte[] b=new byte[4096];int n;
   while((n=input.Read(b,0,b.Length))>0){data.Write(b,0,n);Need(data.Length<=65536,"Status too large");}return System.Text.Encoding.UTF8.GetString(data.ToArray());
  }
 }

 static void MonitorPrinter(){
  string name=System.Text.Encoding.UTF8.GetString(Convert.FromBase64String("__PRINTER_NAME_BASE64__"));
  while(true){
   uint status=0;string json="";
   try{
    json=ReadStatus();
    if(!Flag(json,"connected")||!Flag(json,"responsive"))status=0x80;
    else if(!Flag(json,"fresh"))status=0x100002;
    else {if(Flag(json,"service_error"))status|=0x100002;if(Flag(json,"paper_jam"))status|=8;if(Flag(json,"paper_required"))status|=0x10;
     if(Flag(json,"cover_open"))status|=0x00400000;if(Flag(json,"toner_warning"))status|=0x20000;if(Flag(json,"active"))status|=0x400;}
   }catch{status=0x80;}
   if(File.Exists(Pending))status|=0x100002;
   try{File.WriteAllText(Path.Combine(Root,"printer-state.json"),json);
    string shared=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"ESP32PrinterStatus","__STATION_ID__","cloud-state.json");
    File.WriteAllText(shared,json);
    IntPtr handle;PrinterDefaults defaults=new PrinterDefaults();defaults.Access=12;
    if(OpenPrinter(name,out handle,ref defaults)){try{uint needed;GetPrinter(handle,6,IntPtr.Zero,0,out needed);
      if(needed<4||needed>64)throw new IOException("Invalid printer status size");
      IntPtr data=System.Runtime.InteropServices.Marshal.AllocHGlobal((int)needed);uint current;
      try{if(!GetPrinter(handle,6,data,needed,out needed))throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error());current=(uint)System.Runtime.InteropServices.Marshal.ReadInt32(data);}
      finally{System.Runtime.InteropServices.Marshal.FreeHGlobal(data);}status=(current&~(uint)(0x80|2|8|0x10|0x00400000|0x20000|0x400|0x100000))|status;if(!SetPrinter(handle,6,ref status,0))File.WriteAllText(Path.Combine(Root,"monitor-error.txt"),"SetPrinter: "+System.Runtime.InteropServices.Marshal.GetLastWin32Error());else File.Delete(Path.Combine(Root,"monitor-error.txt"));}finally{ClosePrinter(handle);}}else throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error());
   }catch(Exception e){try{File.WriteAllText(Path.Combine(Root,"monitor-error.txt"),e.Message);}catch{}}
   Thread.Sleep(2000);
  }
 }
 static void Note(string text){File.WriteAllText(Path.Combine(Root,"status.txt"),DateTime.Now.ToString("s")+" "+text);}
 static void ArchiveEmptyCaptures(string folder){
  if(File.Exists(Path.Combine(folder,"pending.txt"))||File.Exists(Path.Combine(folder,"cloud-job.txt")))return;
  foreach(string file in Directory.GetFiles(folder,"*.capt")){
   if(File.Exists(file+".progress"))continue;
   using(FileStream input=File.Open(file,FileMode.Open,FileAccess.Read,FileShare.None)){if(input.Length!=0)continue;}
   // Full capture validation precedes USB submission; zero bytes without a
   // progress/receipt file cannot contain a submitted page. Preserve for audit.
   string archive=Path.Combine(folder,"Archived");Directory.CreateDirectory(archive);
   File.Move(file,Path.Combine(archive,"empty-"+Guid.NewGuid().ToString("N")+"-"+Path.GetFileName(file)));
  }
 }

 [System.Runtime.Serialization.DataContract] sealed class CloudConfig {
  [System.Runtime.Serialization.DataMember] public int schema=0;
  [System.Runtime.Serialization.DataMember] public string station_id=null;
  [System.Runtime.Serialization.DataMember] public string token=null;
 }
 [System.Runtime.Serialization.DataContract] sealed class CloudReceipt {
  [System.Runtime.Serialization.DataMember] public int schema=0;
  [System.Runtime.Serialization.DataMember] public string station_id=null,client_job_id=null,sha256=null,state=null;
  [System.Runtime.Serialization.DataMember] public int total=0,completed=0;
  [System.Runtime.Serialization.DataMember] public bool progress_known=false;
 }
 static T CloudJson<T>(byte[] bytes){
  Need(bytes.Length<=65536,"Cloud response too large");
  using(MemoryStream s=new MemoryStream(bytes))return (T)new System.Runtime.Serialization.Json.DataContractJsonSerializer(typeof(T)).ReadObject(s);
 }
 static CloudConfig ReadCloud(){
  string path=Path.Combine(Root,"cloud.json");if(!File.Exists(path))return null;
  byte[] bytes=File.ReadAllBytes(path);Need(bytes.Length<=4096,"Cloud configuration too large");
  CloudConfig c=CloudJson<CloudConfig>(bytes);
  Need(c!=null&&c.schema==1&&c.station_id=="__STATION_ID__"&&c.token!=null&&System.Text.RegularExpressions.Regex.IsMatch(c.token,@"\A[A-Za-z0-9_-]{32,256}\z"),"Invalid client cloud configuration");return c;
 }
 static byte[] CloudPrepared(Job job){
  using(MemoryStream s=new MemoryStream())using(BinaryWriter w=new BinaryWriter(s)){
   w.Write(System.Text.Encoding.ASCII.GetBytes("ESPJOB1\n"));w.Write((ushort)job.Pages.Count);w.Write((ushort)job.Copies);w.Write((byte)job.Duplex);w.Write((byte)(job.Collate?1:0));w.Write((ushort)0);
   int bands=0;foreach(Page page in job.Pages){
    Need(page.Parameters.Length==64&&page.Bands.Count>0,"Invalid prepared page");w.Write(page.Parameters);w.Write((uint)page.Bands.Count);
    foreach(byte[] band in page.Bands){Need(band.Length>0,"Empty band");w.Write((uint)band.Length);w.Write(band);}
    bands+=page.Bands.Count;Need(bands<=4096&&s.Length<=4*1024*1024,"Cloud job exceeds 4096 bands / 4 MiB");
   }return s.ToArray();
  }
 }
 static string CloudHash(byte[] bytes){using(var sha=System.Security.Cryptography.SHA256.Create())return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-","").ToLowerInvariant();}
 static CloudReceipt CloudRequest(CloudConfig c,string method,string id,byte[] body,string hash,string title){
  for(int attempt=0;;attempt++){
   try{return CloudRequestOnce(c,method,id,body,hash,title);}catch(WebException e){
    var response=e.Response as HttpWebResponse;int code=response==null?HttpCode(e):(int)response.StatusCode;if(response!=null)response.Close();
    e.Data["http"]=code;if(attempt>=2 || (code!=0&&code!=408&&code!=429&&code<500))throw;
    Thread.Sleep(2000);
   }
  }
 }
 static CloudReceipt CloudRequestOnce(CloudConfig c,string method,string id,byte[] body,string hash,string title){
  ServicePointManager.SecurityProtocol|=SecurityProtocolType.Tls12;
  HttpWebRequest r=(HttpWebRequest)WebRequest.Create("https://quanly.lophocbinhminh.com/api/print/v1/client/stations/"+c.station_id+"/jobs/"+id);
  r.Method=method;r.AllowAutoRedirect=false;r.Timeout=120000;r.ReadWriteTimeout=120000;r.Headers["Authorization"]="Bearer "+c.token;
  if(body!=null){r.ContentType="application/vnd.esp32.espjob";r.ContentLength=body.Length;r.Headers["X-Content-SHA256"]=hash;
   r.Headers["X-Print-Title-Base64"]=Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(title));r.Headers["X-Print-Client-OS"]="windows";
   using(Stream output=r.GetRequestStream())output.Write(body,0,body.Length);
  }
  using(HttpWebResponse response=(HttpWebResponse)r.GetResponse()){
   Need((int)response.StatusCode>=200&&(int)response.StatusCode<300,"Cloud rejected request");
   using(Stream input=response.GetResponseStream())using(MemoryStream data=new MemoryStream()){
    byte[] block=new byte[4096];int n;while((n=input.Read(block,0,block.Length))>0){data.Write(block,0,n);Need(data.Length<=65536,"Cloud response too large");}return CloudJson<CloudReceipt>(data.ToArray());
   }
  }
 }
 static string CloudId(string file,string hash){return "client-"+CloudHash(System.Text.Encoding.UTF8.GetBytes("__STATION_ID__"+"\n"+Path.GetFileNameWithoutExtension(file)+"\n"+hash)).Substring(0,48);}
 static int CloudRetryMs=15000;
 static int HttpCode(Exception e){return e.Data.Contains("http")?(int)e.Data["http"]:0;}
 // Receipt of an earlier job: the server decides. Ended (completed/failed/cancelled/
 // uncertain, 404/410 gone, no credential) archives receipt and capture, never resent.
 // Queued/printing and auth/network/identity doubt keep both. True when archived.
 static bool SettleCloudReceipt(){
  string receipt=Path.Combine(Root,"cloud-job.txt");if(!File.Exists(receipt))return true;
  string[] saved=File.ReadAllText(receipt).Split('\n');string state="invalid";
  if(saved.Length==3&&System.Text.RegularExpressions.Regex.IsMatch(saved[0],@"\Aclient-[0-9a-f]{48}\z")){
   CloudConfig c=null;try{c=ReadCloud();}catch(Exception){}
   state="unverifiable";
   if(c!=null){
    Note("Checking previous cloud job with server; nothing is resent");
    try{
     CloudReceipt r=CloudRequest(c,"GET",saved[0],null,saved[1],"");
     if(r==null||r.schema!=1||r.station_id!=c.station_id||r.client_job_id!=saved[0]||r.sha256!=saved[1]){Note("Previous cloud job identity unverified; receipt kept, retrying");return false;}
     state=r.state??"";
    }catch(WebException e){int code=HttpCode(e);if(code!=404&&code!=410){Note("Previous cloud job unverified ("+e.Message+"); receipt kept, retrying");return false;}state="missing";}
    catch(InvalidDataException e){Note("Previous cloud job unverified ("+e.Message+"); receipt kept, retrying");return false;}
    catch(System.Runtime.Serialization.SerializationException){Note("Previous cloud job unverified (invalid response); receipt kept, retrying");return false;}
    if(Array.IndexOf(new string[]{"completed","failed","cancelled","uncertain","missing"},state)<0){Note("Previous cloud job "+state+" on server; waiting, this job starts after it ends");return false;}
   }
  }
  ArchiveCloudReceipt(state,saved.Length==3?Path.Combine(Root,Path.GetFileName(saved[2])):null);return true;
 }
 static void ArchiveCloudReceipt(string state,string capture){
  string receipt=Path.Combine(Root,"cloud-job.txt"),done=Path.Combine(Root,"cloud-completed.txt");
  string archive=Path.Combine(Root,"Archived");Directory.CreateDirectory(archive);string tag="cloud-"+state+"-"+DateTime.UtcNow.ToString("yyyyMMdd-HHmmss")+"-"+Guid.NewGuid().ToString("N").Substring(0,8)+"-";
  if(capture!=null)foreach(string f in new string[]{capture,capture+".progress"})if(File.Exists(f))File.Move(f,Path.Combine(archive,tag+Path.GetFileName(f)));
  if(state=="completed"){if(File.Exists(done))File.Replace(receipt,done,null);else File.Move(receipt,done);}
  else File.Move(receipt,Path.Combine(archive,tag+"cloud-job.txt"));
  Note("Previous cloud job "+state+"; receipt archived, never resent");
 }
 // Network/server/auth trouble retries the same idempotent request instead of
 // stopping; only a permanent rejection (rethrown) ends the job, never resent.
 static CloudReceipt CloudRetry(CloudConfig c,string method,string id,byte[] body,string hash,string title){
  while(true){
   try{return CloudRequest(c,method,id,body,hash,title);}
   catch(WebException e){int code=HttpCode(e);if(code==409||code==410||code==413||code==415||code==422||(code==404&&method=="GET"))throw;Note("Cloud unavailable ("+e.Message+"); retrying the same job, nothing sent twice");}
   catch(InvalidDataException e){Note("Cloud response invalid ("+e.Message+"); retrying the same job");}
   catch(System.Runtime.Serialization.SerializationException){Note("Cloud response invalid; retrying the same job");}
   Thread.Sleep(CloudRetryMs);
  }
 }
 static bool CloudSelected(Job job,string file){
  string receipt=Path.Combine(Root,"cloud-job.txt");
  if(File.Exists(receipt)&&File.ReadAllText(receipt).EndsWith("\n"+Path.GetFileName(file)))return true;
  while(!SettleCloudReceipt())Thread.Sleep(CloudRetryMs);
  string done=Path.Combine(Root,"cloud-completed.txt");if(!File.Exists(done))return false;
  string saved=File.ReadAllText(done);if(!saved.EndsWith("\n"+Path.GetFileName(file)))return false;
  string hash=CloudHash(CloudPrepared(job));return saved==CloudId(file,hash)+"\n"+hash+"\n"+Path.GetFileName(file);
 }
 static void CloudSend(CloudConfig c,Job job,string file){
  byte[] bytes=CloudPrepared(job);string hash=CloudHash(bytes);string id=CloudId(file,hash);
  string receipt=Path.Combine(Root,"cloud-job.txt"),value=id+"\n"+hash+"\n"+Path.GetFileName(file);
  if(File.Exists(receipt)&&File.ReadAllText(receipt)!=value)while(!SettleCloudReceipt())Thread.Sleep(CloudRetryMs);
  if(!File.Exists(receipt))using(FileStream f=new FileStream(receipt,FileMode.CreateNew,FileAccess.Write,FileShare.Read)){byte[] b=System.Text.Encoding.UTF8.GetBytes(value);f.Write(b,0,b.Length);f.Flush(true);}
  CloudReceipt r;
  try{r=CloudRetry(c,"PUT",id,bytes,hash,Path.GetFileNameWithoutExtension(file));}
  catch(WebException e){int code=HttpCode(e);EndCloud(file,code==410?"missing":"rejected","Cloud rejected job (HTTP "+code+"); not resent");return;}
  while(true){
   if(r==null||r.schema!=1||r.station_id!=c.station_id||r.client_job_id!=id||r.sha256!=hash){EndCloud(file,"mismatch","Cloud receipt identity mismatch; not resent");return;}
   if(!System.Text.RegularExpressions.Regex.IsMatch(r.state??"",@"\A(queued|claimed|downloading|printing|waiting_printer|paused|uncertain|completed|failed|cancelled)\z")){EndCloud(file,"invalid","Invalid cloud state; not resent");return;}
   string note="Cloud "+r.state+(r.progress_known?" "+r.completed+"/"+r.total:"; progress unknown");Note(note);File.AppendAllText(file+".progress",note+"\r\n");
   if(r.state=="completed"){
    string done=Path.Combine(Root,"cloud-completed.txt");if(File.Exists(done))File.Replace(receipt,done,null);else File.Move(receipt,done);return;
   }
   if(r.state=="failed"||r.state=="cancelled"||r.state=="uncertain"){EndCloud(file,r.state,"Cloud job "+r.state+" on server; not resent");return;}
   Thread.Sleep(2000);
   try{r=CloudRetry(c,"GET",id,null,hash,"");}
   catch(WebException e){int code=HttpCode(e);EndCloud(file,code==404||code==410?"missing":"rejected","Cloud job status unavailable (HTTP "+code+"); not resent");return;}
  }
 }
 // The job ends without resend; the caller retires its capture as for a completed job.
 static void EndCloud(string file,string state,string message){
  string archive=Path.Combine(Root,"Archived");Directory.CreateDirectory(archive);
  File.Move(Path.Combine(Root,"cloud-job.txt"),Path.Combine(archive,"cloud-"+state+"-"+DateTime.UtcNow.ToString("yyyyMMdd-HHmmss")+"-"+Guid.NewGuid().ToString("N").Substring(0,8)+"-cloud-job.txt"));
  File.AppendAllText(file+".progress",message+"\r\n");Note(message);
 }

 static void Send(string file) {
  Job job=Parse(File.ReadAllBytes(file));Need(!File.Exists(Pending),"Uncertain previous job; inspect pending.txt");
  CloudConfig cloud=null;
  if(CloudSelected(job,file)){cloud=ReadCloud();Need(cloud!=null,"Cloud receipt exists but client is not configured");CloudSend(cloud,job,file);return;}
  bool lanTouched=false;
  Stopwatch elapsed=Stopwatch.StartNew();
  while(true){
   try{
    using(TcpClient c=Connect()){lanTouched=true;PrintJob(c.GetStream(),job,delegate(int number,string state){
     if(number==0 && !File.Exists(Pending)){using(FileStream marker=new FileStream(Pending,FileMode.CreateNew,FileAccess.Write,FileShare.Read)){
      byte[] text=System.Text.Encoding.UTF8.GetBytes(file+" job started; no automatic retry.\r\n");marker.Write(text,0,text.Length);marker.Flush(true);
     }}
     string message=state+" page "+number+" at "+elapsed.Elapsed.TotalSeconds.ToString("F2")+"s";
     File.AppendAllText(file+".progress",message+"\r\n");Note(message);
    },Path.GetFileNameWithoutExtension(file));}
    File.Delete(Pending);break;
   }catch(Exception e){
    if(!lanTouched){cloud=ReadCloud();if(cloud!=null){CloudSend(cloud,job,file);return;}}
    bool recover=__RECOVERY_SUPPORTED__ && (File.Exists(Pending)||e.Message.StartsWith("RECOVERY_WAIT:"));
    if(e.Message.StartsWith("Operator cancelled")){File.Delete(Pending);File.AppendAllText(file+".progress","Cancelled by operator\r\n");Note("Cancelled by operator");return;}
    if(e is InvalidDataException || (File.Exists(Pending)&&!recover))throw;
    Note(recover?"ESP giữ điểm khôi phục; chờ máy in bật lại và hết lỗi.":"Waiting for ESP: "+e.Message);Thread.Sleep(1000);
   }
  }
  Note("Completed "+job.Pages.Count*job.Copies+" page(s) in "+elapsed.Elapsed.TotalSeconds.ToString("F2")+"s");
 }
 static void Receive(NetworkStream s,string file) {
  s.ReadTimeout=60000;int total=0;using(FileStream f=new FileStream(file,FileMode.CreateNew,FileAccess.Write,FileShare.Read)){
   while(true){byte[] h=ReadExact(s,4);int op=U16(h,0),header=4;long n=U16(h,2);byte[] extra=null;
    if(op==0x8200){extra=ReadExact(s,4);n=U32(extra,0);header=8;}
    Need(n>=header && n<=Limit-total,"Job exceeds limit or invalid packet length");f.Write(h,0,4);if(extra!=null)f.Write(extra,0,4);
    int left=(int)n-header;while(left>0){byte[] block=ReadExact(s,Math.Min(65536,left));f.Write(block,0,block.Length);left-=block.Length;}total+=(int)n;
    if(op==3){Need(n==4,"Invalid job end");f.Flush(true);return;}
   }
  }
 }
 sealed class TestPrinter : Stream {
  readonly Queue<byte> replies=new Queue<byte>();
  public uint ResumeBase;public int FaultReads;
  public int Reservations,Releases,Decoded,Printing,Printed,MaxAhead,MaxWaiting,StatusReads;public List<int> Raster=new List<int>();
  public override void Write(byte[] b,int offset,int count){
   int op=U16(b,offset);byte[] data=new byte[2];data[1]=1;
   if(op==0xF005){data=new byte[6];data[1]=1;Put32(data,2,ResumeBase);}
   if(op==0xA1A1){data=new byte[4];Put16(data,2,0x2A94);}
   if(op==0xA2A0){Reservations++;data=new byte[4];Put16(data,2,7);}
   if(op==0xE0A9)Releases++;
   if(op==0xC0A0)Raster.Add(b[offset+4]);
   if(op==0xC0A4){Decoded++;StatusReads=0;MaxAhead=Math.Max(MaxAhead,Decoded-Printed);MaxWaiting=Math.Max(MaxWaiting,Decoded-Printing);}
   if(op==0xA0A8){
    // Page one starts before it exits; page three must arrive before any exit.
    Need(++StatusReads<32,"Pipeline waited for paper exit instead of engine start");
    Printing=Math.Max(0,Decoded-1);if(Decoded>=3 || ResumeBase>0)Printed=Decoded;
    data=new byte[36];Put16(data,14,Decoded);Put16(data,16,Printing);Put16(data,18,Printed);Put16(data,20,Printed);if(FaultReads>0){Put16(data,12,0x100);FaultReads--;}
   }
   if((op>>8)==0xC0 || (op>>8)==0xD0)return;
   foreach(byte v in Packet(op,data))replies.Enqueue(v);
  }
  public override int Read(byte[] b,int offset,int count){int n=Math.Min(count,replies.Count);for(int i=0;i<n;i++)b[offset+i]=replies.Dequeue();return n;}
  public override bool CanRead{get{return true;}}public override bool CanWrite{get{return true;}}public override bool CanSeek{get{return false;}}
  public override long Length{get{throw new NotSupportedException();}}public override long Position{get{throw new NotSupportedException();}set{throw new NotSupportedException();}}
  public override void Flush(){}public override long Seek(long o,SeekOrigin so){throw new NotSupportedException();}public override void SetLength(long n){throw new NotSupportedException();}
 }
 static void SelfTest() {
  MemoryStream f=new MemoryStream();Action<int,byte[]> add=delegate(int op,byte[] d){byte[] b=Packet(op,d);f.Write(b,0,b.Length);};
  byte[] start=new byte[36];Put32(start,0,0xFADEDACE);Put32(start,4,1);Put32(start,8,1);Put32(start,12,1);add(1,start);byte[] metadata=new byte[108];Put32(metadata,0,9);add(2,metadata);
  byte[] p=new byte[40];Put16(p,2,0x2A94);p[13]=0x11;Put16(p,30,4960);Put16(p,32,7014);add(0xD0A0,p);add(0xD0A4,new byte[8]);add(0xD0A1,null);
  byte[] raster=new byte[9];Put16(raster,0,0x8200);Put16(raster,2,256);Put32(raster,4,9);raster[8]=1;f.Write(raster,0,raster.Length);add(0xC0A4,null);add(0xD0A2,null);add(4,new byte[4]);add(3,null);
  byte[] job=f.ToArray();Job parsed=Parse(job);Need(parsed.Pages.Count==1,"Parser self-test failed");
  Need(parsed.Pages[0].Parameters[8]==2 && parsed.Pages[0].Parameters[40]==1,"A4/plain normalization failed");
  byte[] copies=(byte[])job.Clone();Put32(copies,8,2);Put32(copies,12,0);Job copyJob=Parse(copies);Need(copyJob.Copies==2 && !copyJob.Collate,"Copy metadata failed");
  bool rejected=false;try{Parse(Part(job,0,job.Length-1));}catch(InvalidDataException){rejected=true;}Need(rejected,"Truncated job accepted");
  MemoryStream multi=new MemoryStream();multi.Write(job,0,40);multi.Write(job,40,job.Length-44);multi.Write(job,40,job.Length-44);multi.Write(job,job.Length-4,4);
  Need(Parse(multi.ToArray()).Pages.Count==2,"Multipage parser failed");
  byte[] bad=(byte[])job.Clone();Put32(bad,16,4);rejected=false;try{Parse(bad);}catch(InvalidDataException){rejected=true;}Need(rejected,"Invalid duplex mode accepted");
  Job pipeline=Parse(multi.ToArray());pipeline.Pages[0].Bands[0][0]=11;pipeline.Pages[1].Bands[0][0]=22;pipeline.Copies=2;
  foreach(bool collate in new bool[]{true,false}){
   pipeline.Collate=collate;TestPrinter printer=new TestPrinter();
   PrintJob(printer,pipeline,delegate(int n,string state){});
   Need(printer.Reservations==1 && printer.Releases==1 && printer.Decoded==4 && printer.MaxAhead==3 && printer.MaxWaiting==2,"Job session/pipeline regression");
   Need(String.Join(",",printer.Raster.ToArray())==(collate?"11,22,11,22":"11,11,22,22"),"Copy order regression");
  }
  TestPrinter faultPrinter=new TestPrinter();faultPrinter.FaultReads=2;
  PrintJob(faultPrinter,pipeline,delegate(int n,string state){});
  Need(faultPrinter.Reservations==1 && faultPrinter.Releases==1 && faultPrinter.FaultReads==0,"Clear fault in same session without power cycle");
  pipeline.Duplex=2;pipeline.Collate=true;
  List<Page> duplexPlan=Plan(pipeline);
  Need(duplexPlan.Count==4 && duplexPlan[0].Bands[0][0]==22 && duplexPlan[1].Bands[0][0]==11,"Duplex back/front order failed");
  Need((duplexPlan[0].Parameters[9]&6)==4 && (duplexPlan[1].Parameters[9]&6)==2,"Duplex side flags failed");
  if(__RECOVERY_SUPPORTED__){
   TestPrinter resumed=new TestPrinter();resumed.ResumeBase=2;
   PrintJob(resumed,pipeline,delegate(int n,string state){},"retry-job");
   Need(resumed.Decoded==2 && String.Join(",",resumed.Raster.ToArray())=="22,11","Recovery must skip completed sheet and resend duplex pair");
   TestPrinter done=new TestPrinter();done.ResumeBase=UInt32.MaxValue-2;
   PrintJob(done,pipeline,delegate(int n,string state){},"completed-job");
   Need(done.Reservations==0 && done.Raster.Count==0,"Lost final ACK must not print again");
   TestPrinter wait=new TestPrinter();wait.ResumeBase=UInt32.MaxValue;bool waiting=false;
   try{PrintJob(wait,pipeline,delegate(int n,string state){},"waiting-job");}catch(IOException e){waiting=e.Message.StartsWith("RECOVERY_WAIT:");}
   Need(waiting && wait.Reservations==0,"Waiting printer must not receive raster");
  }
  pipeline.Pages.Add(pipeline.Pages[0]);pipeline.Copies=1;duplexPlan=Plan(pipeline);
  Need(duplexPlan.Count==3 && (duplexPlan[2].Parameters[9]&6)==0,"Odd final sheet failed");
  Console.WriteLine("PASS: parser, A4, truncation, one job session, two-page pipeline, copy ordering");
 }
 public static int Main(string[] args) {
  try{
   if(args.Length==1 && args[0]=="--monitor"){Directory.CreateDirectory(Root);MonitorPrinter();return 0;}
   if(args.Length==1 && args[0]=="--self-test"){SelfTest();return 0;}
   if(args.Length==2 && args[0]=="--check"){Job j=Parse(File.ReadAllBytes(args[1]));Console.WriteLine(j.Pages.Count+" page(s), "+j.Copies+" copies");return 0;}
   Directory.CreateDirectory(Root);bool created;
   using(Mutex mutex=new Mutex(true,"Global\\ESP32CaptBridge-__STATION_ID__",out created)){
    Need(created,"Another bridge is running");
    if(args.Length==2 && args[0]=="--send"){Send(args[1]);return 0;}
    Need(args.Length==0,"Unsupported arguments");
    ArchiveEmptyCaptures(Root);
    Thread monitor=new Thread(MonitorPrinter);monitor.IsBackground=true;monitor.Start();monitorStarted=true;
    string cloudReceipt=Path.Combine(Root,"cloud-job.txt");
    if(File.Exists(cloudReceipt)){
     // Its own capture resumes the same idempotent upload: the server dedups by ID.
     string[] saved=File.ReadAllText(cloudReceipt).Split('\n');string own=saved.Length==3?Path.Combine(Root,Path.GetFileName(saved[2])):null;
     CloudConfig cloud=null;try{cloud=ReadCloud();}catch(Exception){}
     if(own!=null&&File.Exists(own)&&cloud!=null){Send(own);File.Delete(own);File.Delete(own+".progress");}
    }
    // Any other old receipt: ask the server; archived once ended, waits while it runs.
    while(!SettleCloudReceipt())Thread.Sleep(CloudRetryMs);
    Need(!File.Exists(Pending) && Directory.GetFiles(Root,"*.capt").Length==0,"Uncertain previous job; inspect bridge folder. Status monitor remains active.");
    TcpListener listener=new TcpListener(IPAddress.Loopback,__LOCAL_PORT__);listener.Start(1);Note("Ready on localhost:__LOCAL_PORT__");
    while(true){string file=Path.Combine(Root,DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fffffff")+".capt");
     bool empty=false;
     using(TcpClient client=listener.AcceptTcpClient()){
      try{
       // Nonsecret event, readable by the desktop monitor. Captures stay protected.
       try{File.WriteAllText(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),"ESP32PrinterStatus","__STATION_ID__","print-event.txt"),Guid.NewGuid().ToString("N"));}catch(IOException){}catch(UnauthorizedAccessException){}
       Receive(client.GetStream(),file);
      }
      catch(EndOfStreamException){if(File.Exists(file) && new FileInfo(file).Length==0){File.Delete(file);empty=true;}else throw;}
     }
     if(empty)continue;
     Note("Printing "+Path.GetFileName(file));Send(file);File.Copy(file+".progress",Path.Combine(Root,"last-job.txt"),true);File.Delete(file);File.Delete(file+".progress");
    }
   }
  }catch(Exception e){try{Directory.CreateDirectory(Root);Note("STOPPED: "+e.Message);}catch{}Console.Error.WriteLine(e.ToString());if(monitorStarted){while(true)Thread.Sleep(1000);}return 1;}
 }
}
'@
$sourceCode=$sourceCode.Replace('__RECOVERY_SUPPORTED__',$(if ($profile.lan_recovery_version -ge 1) {'true'} else {'false'})).Replace('__METADATA_SUPPORTED__',$(if ($profile.lan_metadata_version -ge 1) {'true'} else {'false'})).Replace('__STATION_IP__',$StationIP).Replace('__STATION_ID__',$stationId).Replace('__LOCAL_PORT__',[string]$localPort).Replace('__PRINTER_NAME_BASE64__',[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($PrinterName)))
[IO.File]::WriteAllText("$root\bridge.cs",$sourceCode)
$staged=Join-Path $root 'bridge.new.exe'
if (Test-Path $staged) { Remove-Item $staged }
if ($CloudConfig -and !(Test-Path -LiteralPath $CloudConfig -PathType Leaf)) {throw 'Cloud configuration file not found'}
if (!$CloudConfig) { $CloudConfig=Join-Path $PSScriptRoot ($stationId+'.cloud.json') }
if (Test-Path -LiteralPath $CloudConfig) {
 $cloudBytes=[IO.File]::ReadAllBytes($CloudConfig)
 if ($cloudBytes.Length -gt 4096) {throw 'Cloud configuration too large'}
 $cloud=[Text.Encoding]::UTF8.GetString($cloudBytes) | ConvertFrom-Json
 if ($cloud.schema -ne 1 -or $cloud.station_id -cne $stationId -or $cloud.token -cnotmatch '\A[A-Za-z0-9_-]{32,256}\z') {throw 'Invalid cloud client configuration'}
 # Keep the credential that uploaded an old receipt: the new bridge asks the server with it.
 if ((Test-Path "$root\cloud-job.txt") -and (Test-Path "$root\cloud.json")) {Write-Warning 'Previous cloud job not settled yet; kept current cloud credential. The bridge settles it automatically.'}
 else {[IO.File]::WriteAllText((Join-Path $root 'cloud.json'),($cloud | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))}
}
# Automatic trusted-LAN enrollment. Verifier and cloud token never cross LAN.
if (!(Test-Path "$root\cloud.json")) {
 try {
  $record=Join-Path $root 'enrollment.json'
  if (Test-Path $record) {$enrollment=Get-Content -Raw $record | ConvertFrom-Json} else {
   $random=New-Object byte[] 48
   $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
   try {$rng.GetBytes($random)} finally {$rng.Dispose()}
   $hex=([BitConverter]::ToString($random)).Replace('-','').ToLowerInvariant()
   $enrollment=@{client_id=$hex.Substring(0,32);verifier=$hex.Substring(32)}
   [IO.File]::WriteAllText($record,($enrollment | ConvertTo-Json -Compress))
  }
  if ($enrollment.client_id -cnotmatch '\A[0-9a-f]{32}\z' -or $enrollment.verifier -cnotmatch '\A[0-9a-f]{64}\z') {throw 'Invalid enrollment record'}
  $sha=[Security.Cryptography.SHA256]::Create()
  try {$challenge=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($enrollment.verifier)))).Replace('-','').ToLowerInvariant()} finally {$sha.Dispose()}
  [Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  if ($RemoteStationID) {
   $request=@{schema=1;station_id=$stationId;client_id=$enrollment.client_id;verifier=$enrollment.verifier;client_os='windows';name='Windows computer'} | ConvertTo-Json -Compress
   $config=Invoke-RestMethod -Method Post -Uri 'https://quanly.lophocbinhminh.com/api/print/v1/client/install/enroll' -ContentType 'application/json' -Body $request -TimeoutSec 20
  } else {
  $request=@{schema=1;client_id=$enrollment.client_id;challenge=$challenge;client_os='windows';name='Windows computer'} | ConvertTo-Json -Compress
  $reply=$null
  for ($attempt=0;$attempt -lt 12;$attempt++) {
   $reply=Invoke-RestMethod -Method Post -Uri "http://$StationIP/setup/enroll" -Headers @{'X-ESP32-Enrollment'='1'} -ContentType 'application/json' -Body $request -TimeoutSec 20
   if ($reply.ticket) {break};Start-Sleep -Seconds 1
  }
  if ($reply.schema -ne 1 -or $reply.station_id -cne $stationId -or $reply.client_id -cne $enrollment.client_id -or $reply.challenge -cne $challenge -or $reply.ticket -cnotmatch '\A[A-Za-z0-9_-]{32,128}\z') {throw 'Enrollment identity mismatch'}
  $redeem=@{schema=1;station_id=$stationId;client_id=$enrollment.client_id;ticket=$reply.ticket;verifier=$enrollment.verifier} | ConvertTo-Json -Compress
  [Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $config=Invoke-RestMethod -Method Post -Uri 'https://quanly.lophocbinhminh.com/api/print/v1/client/enroll' -ContentType 'application/json' -Body $redeem -TimeoutSec 20
  }
  if ($config.schema -ne 1 -or $config.station_id -cne $stationId -or $config.client_id -cne $enrollment.client_id -or $config.token -cnotmatch '\A[A-Za-z0-9_-]{32,256}\z') {throw 'Invalid cloud enrollment'}
  [IO.File]::WriteAllText((Join-Path $root 'cloud.json'),(@{schema=1;station_id=$stationId;token=$config.token} | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
  Write-Host 'Cloud fallback enabled. Rendering stays on this computer.'
 } catch {if ($RemoteStationID) {throw 'Remote enrollment unavailable. Rerun installer after server API is ready.'};Write-Warning 'LAN installation continues. Cloud enrollment unavailable; rerun installer after station/server update.'}
}
Add-Type -TypeDefinition $sourceCode -ReferencedAssemblies System.dll,System.Core.dll,System.Xml.dll,System.Runtime.Serialization.dll -OutputAssembly $staged -OutputType ConsoleApplication
& $staged --self-test
if ($LASTEXITCODE -ne 0) { throw 'Bridge self-test failed. Existing bridge was not stopped.' }
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class EspRenderDriver {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
 public struct INFO3 {
  public uint cVersion;
  public string pName,pEnvironment,pDriverPath,pDataFile,pConfigFile,pHelpFile,pDependentFiles,pMonitorName,pDefaultDataType;
 }
 [DllImport("winspool.drv", EntryPoint="AddPrinterDriverExW",CharSet=CharSet.Unicode,SetLastError=true)]
 public static extern bool Add(string server,uint level,ref INFO3 info,uint flags);
}
'@
$info=New-Object EspRenderDriver+INFO3
$info.cVersion=3
$info.pName=$driverName
$info.pEnvironment='Windows x64'
$info.pDriverPath=$source.DriverPath
$info.pDataFile=$source.DataFile
$info.pConfigFile=$source.ConfigFile
$info.pHelpFile=$source.HelpFile
$info.pDependentFiles=($source.DependentFiles -join "`0")+"`0`0"
$info.pMonitorName=$null
$info.pDefaultDataType='RAW'
if (!(Get-PrinterDriver -Name $driverName -ErrorAction SilentlyContinue) -and ![EspRenderDriver]::Add($null,3,[ref]$info,0x18)) { throw (New-Object ComponentModel.Win32Exception([Runtime.InteropServices.Marshal]::GetLastWin32Error())) }
$task=Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if (!$bridgeStopped -and @(Get-Printer | Where-Object { $_.PortName -eq $portName -and $_.JobCount -ne 0 }).Count) { throw 'A new print job arrived during setup. Existing bridge was not stopped.' }
if ($task) { Stop-ScheduledTask -TaskName $taskName; Start-Sleep -Seconds 1 }
Move-Item -Force $staged "$root\bridge.exe"
& icacls.exe "$root\*" /reset /T /Q | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot secure bridge files.' }
$a=New-ScheduledTaskAction -Execute "$root\bridge.exe"
$s=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $taskName -Action $a -Trigger (New-ScheduledTaskTrigger -AtStartup) -Settings $s -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
$ready=$false
for($i=0;$i -lt 10;$i++) {
 Start-Sleep -Seconds 1
 if (Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $localPort -State Listen -ErrorAction SilentlyContinue) { $ready=$true;break }
}
if (!$ready) {
 $note=Get-Content "$root\status.txt" -Raw -ErrorAction SilentlyContinue
 $running=Get-ScheduledTask -TaskName $taskName
 if ($running.State -eq 'Running' -and $note -match 'previous cloud job' -and $note -notmatch '\bSTOPPED:') { Write-Warning 'Bridge waits for the previous cloud job to end on the server; it never resends it and starts printing automatically.' }
 elseif (!$unresolved -or $running.State -ne 'Running' -or $note -notmatch '\bSTOPPED:.*Uncertain previous job') { Write-Host $note;throw 'Bridge did not start.' }
 else { Write-Warning 'Bridge updated and status monitor running. Print listener intentionally blocked by the preserved uncertain job.' }
}
if($ready){$unresolved=(Test-Path "$root\pending.txt") -or @(Get-ChildItem "$root\*.capt" -ErrorAction SilentlyContinue).Count -gt 0}
if (!$port) { Add-PrinterPort -Name $portName -PrinterHostAddress '127.0.0.1' -PortNumber $localPort }
if ($existing) {
 if ($existing.Name -ne $printerName) { Rename-Printer -Name $existing.Name -NewName $printerName }
 Set-Printer -Name $printerName -DriverName $driverName -PortName $portName
 foreach ($duplicate in $stationQueues) {
  if ($duplicate.Name -ne $existing.Name -and $duplicate.Name -ne $printerName) { Remove-Printer -Name $duplicate.Name }
 }
}
else { Add-Printer -Name $printerName -DriverName $driverName -PortName $portName }
if (!$existing) { Set-PrintConfiguration -PrinterName $printerName -PaperSize A4 -DuplexingMode OneSided }
@{id=$stationId;ip=$StationIP;name=$PrinterName} | ConvertTo-Json | Set-Content -Encoding UTF8 "$statusRoot\station.json"
$created=Get-Printer -Name $printerName
if ($created.PortName -ne $portName -or $created.DriverName -ne $driverName) { throw 'Printer verification failed.' }
if ($unresolved) { Write-Host "Updated: $printerName (printing blocked: uncertain previous job retained)" }
else { Write-Host "Ready: $printerName" }
Write-Host 'Use A4 and choose portrait/landscape, simplex/duplex and layout in the Canon driver. Cassette 1 is selected by the bridge.'
Write-Host 'Local bridge starts with Windows. No Mac, remote SSH, or always-on intermediary is required.'
Write-Host "If printing stops, inspect $root\status.txt and pending.txt. Never resend an uncertain page blindly."
