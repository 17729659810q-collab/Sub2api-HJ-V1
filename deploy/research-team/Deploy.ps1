#requires -Version 7.4
param([switch]$Prepare,[switch]$Resume)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite
$root=$site.StateDir
$dir=Join-Path $root 'session'
$bin=Join-Path $env:SystemRoot 'System32\OpenSSH'
$identity=Join-Path $root 'hj_tunnel'
$secret=Join-Path $root 'initial.dpapi'
$log=Join-Path $dir 'install.log'
$ready=Join-Path $dir $(if ($Resume) {'resume.ready'} else {'deploy.ready'})
if ($Resume) {$Prepare=$true}
$hasCredentials=(Test-Path -LiteralPath $identity) -and (Test-Path -LiteralPath "$identity.pub") -and (Test-Path -LiteralPath $secret)
if ($Resume -and !$hasCredentials) {
    throw '恢复安装需要原始隧道私钥和初始密码文件。'
}
$server=$site.Server
[IO.Directory]::CreateDirectory($dir) | Out-Null
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
& icacls.exe $root /inheritance:r /grant:r ('*'+$sid+':(OI)(CI)F') '*S-1-5-18:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE) {throw '无法保护本地凭据目录'}
if (!$Prepare -and !(Test-Path "$root\build\install.sh")) {throw '安装文件缺失，请先在本机运行 Pack.ps1'}
if ($Prepare -and (Test-Path $ready)) {throw '之前的准备文件尚在，请核对安装状态'}
$pin=Join-Path $root 'known_hosts'
if ((Test-Path -LiteralPath $pin) -and [IO.File]::ReadAllText($pin).Trim() -cne $site.KnownHost) {
    throw '主机公钥已更改，请先通过可信渠道核对并处理原部署记录。'
}
Set-Content -LiteralPath $pin -Encoding ascii -Value $site.KnownHost
if (!(Test-Path $identity)) {
    & "$bin\ssh-keygen.exe" -q -t ed25519 -f $identity -N '' -C hj-access
    if ($LASTEXITCODE) {throw '生成本机专用隧道密钥失败'}
}
$publicKey=[IO.File]::ReadAllText("$identity.pub").Trim()
if ($publicKey -cnotmatch '^ssh-ed25519 [A-Za-z0-9+/]{68} hj-access$') {throw '专用隧道公钥错误'}
if (!(Test-Path $secret)) {
    $value='Hj9!'+[Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(18))
    $value | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $secret
    $value=$null
}
function Write-Step([string]$Line){
    Add-Content -LiteralPath $log -Value $Line
    Write-Host $Line
}
if (Test-Path $log) {Copy-Item -LiteralPath $log -Destination (Join-Path $dir ("previous-"+(Get-Date -Format 'yyyyMMddHHmmss')+".log"))}
Set-Content -LiteralPath $log -Value 'HJ_CONNECTING'
$Host.UI.RawUI.WindowTitle='HJ-V1 | Deploy SSH'
if ($Resume) {$Host.UI.RawUI.WindowTitle='HJ-V1 | Resume SSH'}
Write-Host "HJ-V1  独立部署到 $($server):$($site.SshPort)" -ForegroundColor Cyan
Write-Host '仅在下方 OpenSSH 的 password 提示后输入 VPS 的 root 密码，按回车。输入不回显。' -ForegroundColor Yellow
Write-Host '登录后将检查服务器并部署独立站点，成员端口为 8443。请保留本窗口至结束。'
$inspect=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((Read-HJTemplate "inspect.sh" $site)))
$psi=[Diagnostics.ProcessStartInfo]::new("$bin\ssh.exe")
$psi.UseShellExecute=$false
$psi.RedirectStandardInput=$true
$psi.RedirectStandardOutput=$true
$psi.StandardInputEncoding=[Text.UTF8Encoding]::new($false)
$psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$remote="echo $inspect | base64 -d | bash -se && timeout 2400 bash -se"
if ($Resume) {
    $runner=@'
set -eu
test -e /etc/sub2api-hj/managed-v1
test ! -e /etc/sub2api-hj/complete
for i in 1 2 3 4; do
    IFS= read -r msg || exit 1
    if printf '%s' "$msg" | base64 -d | bash -se 2>&1; then exit 0; fi
    if [[ $i != 4 ]]; then echo HJ_AWAIT_RETRY; fi
done
exit 1
'@
    $code=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($runner.Replace([string][char]13,'')))
    $remote="echo $inspect | base64 -d | bash -se && timeout 1800 bash -c `"`$(echo $code | base64 -d)`""
}
foreach ($arg in @('-F','none','-T','-p',[string]$site.SshPort,'-o','StrictHostKeyChecking=yes','-o','HostKeyAlgorithms=ssh-ed25519',
    '-o','GlobalKnownHostsFile=none','-o',('UserKnownHostsFile="'+$pin.Replace('\','/')+'"'),
    '-o','UpdateHostKeys=no','-o','ForwardAgent=no','-o','ClearAllForwardings=yes','-o','ConnectTimeout=20',
    '-o','PreferredAuthentications=password,keyboard-interactive','-o','NumberOfPasswordPrompts=3',
    '-o','ServerAliveInterval=20','-o','ServerAliveCountMax=6',"root@$server",
    $remote)) { $psi.ArgumentList.Add($arg) }
$proc=[Diagnostics.Process]::Start($psi)
try {
    $done=$false
    while ($null -ne ($line=$proc.StandardOutput.ReadLine())) {
        if ($line -match '(?i)password|token=|secret|[a-f0-9]{32,}|Hj9!') {Write-Step '[sensitive line omitted]'} else {Write-Step $line}
        if ($line -eq 'HJ_ALREADY_INSTALLED') {throw '站点已安装完成，停止操作。'}
        if ($line -eq 'HJ_MANAGED' -and !$Resume) {throw '中断实例已写入程序，请核对原始文件并使用 -Resume。'}
        if ($line -eq 'HJ_PENDING_BINARY' -and !$hasCredentials) {throw '首次安装尚未完成，请核对原电脑及安装资料。'}
        if ($Resume -and $line -in @('HJ_FRESH','HJ_PENDING_BINARY')) {throw '服务器没有可复用的程序，请核对首次安装状态。'}
        if ($line -eq 'HJ_INSPECT_COMPLETE' -or ($Resume -and $line -eq 'HJ_AWAIT_RETRY')) {
            if ($Prepare) {
                $options=if ($Resume) {'-Resume -SignalReady'} else {'-SignalReady'}
                Write-Host "已连接。请在另一个终端从同一目录运行 .\Pack.ps1 $options" -ForegroundColor Cyan
                $limit=[datetime]::UtcNow.AddMinutes(25)
                while (!(Test-Path $ready)) {
                    if ($proc.HasExited -or [datetime]::UtcNow -ge $limit) {throw '连接已断开或准备超时'}
                    Start-Sleep 1
                }
            }
            $file=if ($Resume) {Join-Path $dir 'resume.sh'} else {"$root\build\install.sh"}
            $payload=[IO.File]::ReadAllText($file).Replace([string][char]13,'')
            if (!$payload.StartsWith("# HJ target $($site.Origin)" + [char]10)) {throw '安装包目标与当前站点不符，请重新打包。' }
            $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($payload)))
            $checksum=if ($Prepare) {$ready} else {"$file.sha256"}
            if ($digest -ne (Get-Content -LiteralPath $checksum -Raw).Trim()) {throw '安装文件校验失败'}
            if ($Prepare) {Remove-Item -LiteralPath $ready}
            $plain=ConvertFrom-SecureString -SecureString (Get-Content -LiteralPath $secret -Raw | ForEach-Object {ConvertTo-SecureString $_.Trim()}) -AsPlainText
            if ($plain -cnotmatch '^Hj9![A-F0-9]{36}$') {throw '初始凭据格式错误'}
            $payload=$payload.Replace('__HJ_PUB__',$publicKey).Replace('__HJ_PASS__',$plain)
            $plain=$null
            if ($Resume) {
                $proc.StandardInput.Write([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))+[char]10)
                $proc.StandardInput.Flush()
            } else {
                $proc.StandardInput.Write($payload+[char]10)
                $proc.StandardInput.Close()
            }
            $payload=$null
        }
        if ($line -eq 'HJ_READY') {$done=$true}
    }
    $proc.WaitForExit()
    if ($proc.ExitCode -or !$done) {throw "部署未完成，SSH 退出码 $($proc.ExitCode)。"}
    Write-Step 'HJ_OK'
    Write-Host '部署完成。可关闭此窗口。' -ForegroundColor Green
    Start-Sleep 5
} catch {
    Write-Step ('HJ_STOPPED '+$_.Exception.Message)
    [void](Read-Host '请按回车关闭此窗口')
    exit 1
} finally {
    if (!$proc.HasExited) {$proc.Kill()}
    $proc.Dispose()
}
