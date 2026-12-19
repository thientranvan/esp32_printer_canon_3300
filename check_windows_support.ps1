param([string]$Root=$PSScriptRoot)
$ErrorActionPreference='Stop'
$script=Join-Path $Root 'installers/esp32-printer-remote-v3.ps1'
$source=Get-Content -LiteralPath $script -Raw
$cmd=Get-Content -LiteralPath (Join-Path $Root 'installers/ESP32PrinterSupport.cmd') -Raw
$marker='# POWERSHELL PAYLOAD'
$payload=$cmd.Substring($cmd.LastIndexOf($marker)+$marker.Length)
foreach($text in @($source,$payload)){
  $tokens=$null;$errors=$null
  $null=[Management.Automation.Language.Parser]::ParseInput($text,[ref]$tokens,[ref]$errors)
  if($errors.Count){throw ($errors | Out-String)}
}
$embedded=$payload.Split(@('$supportSource=@'''),[StringSplitOptions]::None)[1].Split(@("`n'@"),[StringSplitOptions]::None)[0]
if($embedded.Trim().Replace("`r`n","`n") -cne $source.Trim().Replace("`r`n","`n")){throw 'CMD payload differs from support source'}
$validate=$script
if($PSVersionTable.PSEdition -eq 'Core' -and !$IsWindows){
  # On non-Windows, run the same input/config code without Windows admin APIs.
  $start=$source.IndexOf('$saved =')
  $end=$source.IndexOf('$port = 22222')
  $validate=[scriptblock]::Create('param([switch]$NoReport,[string]$SupportIP,[string]$SupportPublicKey)'+"`n"+'$root=Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())'+"`n"+$source.Substring($start,$end-$start))
}
# Exercise production validation; all these cases must stop before disk/task changes.
foreach($ip in @('1','127.0.0.1','0.0.0.0','224.0.0.1','192.168.1.999',"192.168.1.25`nPermitRootLogin yes")){
  $rejected=$false
  try{& $validate -NoReport -SupportIP $ip -SupportPublicKey 'invalid'}catch{if($_.Exception.Message -like 'Invalid support IPv4*'){$rejected=$true}else{throw}}
  if(!$rejected){throw ('Accepted invalid support address: '+$ip)}
}
foreach($key in @('invalid',('ssh-ed25519 '+('A'*68)),("ssh-ed25519 "+('A'*68)+"`nextra"))){
  $rejected=$false
  try{& $validate -NoReport -SupportIP '192.168.1.25' -SupportPublicKey $key}catch{if($_.Exception.Message -like 'Invalid Ed25519*'){$rejected=$true}else{throw}}
  if(!$rejected){throw 'Accepted invalid public key'}
}
$start=$source.IndexOf('$saved =');$end=$source.IndexOf('$port = 22222')
$inspect=[scriptblock]::Create('param([string]$root,[string]$SupportIP,[string]$SupportPublicKey)'+"`n"+$source.Substring($start,$end-$start)+"`n"+'[pscustomobject]@{ip=$macIP;key=$publicKey}')
$key=[regex]::Match($payload,"-SupportPublicKey '(ssh-ed25519 [^']+)'").Groups[1].Value
if(!$key){throw 'CMD support public key missing'}
$folder=Join-Path ([IO.Path]::GetTempPath()) ('esp32-support-check-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $folder | Out-Null
try{
  $fresh=& $inspect -root $folder -SupportIP '10.20.30.40' -SupportPublicKey $key
  if($fresh.ip -ne '10.20.30.40' -or $fresh.key -ne $key){throw 'Fresh settings failed'}
  @{ip='172.16.0.25';key=$key}|ConvertTo-Json|Set-Content (Join-Path $folder 'support-settings.json')
  $saved=& $inspect -root $folder
  if($saved.ip -ne '172.16.0.25' -or $saved.key -ne $key){throw 'Saved settings not reused'}
  $override=& $inspect -root $folder -SupportIP '192.168.7.8'
  if($override.ip -ne '192.168.7.8' -or $override.key -ne $key){throw 'IP override lost saved key'}
  Remove-Item -LiteralPath (Join-Path $folder 'support-settings.json')
  ('from="192.168.4.25",no-agent-forwarding,no-port-forwarding,no-X11-forwarding '+$key)|Set-Content (Join-Path $folder 'authorized_keys')
  $legacy=& $inspect -root $folder
  if($legacy.ip -ne '192.168.4.25' -or $legacy.key -ne $key){throw 'Legacy authorized_keys migration failed'}
}finally{Remove-Item -LiteralPath $folder -Recurse -Force}
Write-Host 'PASS: parsing, exact CMD payload, input validation, fresh/saved/legacy settings and IP override.'
