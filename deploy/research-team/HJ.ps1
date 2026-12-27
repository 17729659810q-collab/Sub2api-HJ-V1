#requires -Version 7.4
[CmdletBinding()]
param(
    [ValidateSet('Admin', 'Password', 'Stop')]
    [string]$Action = 'Admin',
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite
$stateDir = $site.StateDir
$ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$key = Join-Path $stateDir 'hj_tunnel'
$base = 'http://127.0.0.1:28082'
$adminUrl = "$base/admin/suppliers"
# OpenSSH resolves the relative known_hosts path from the private working directory.
$tunnelArgs = @(
    '-N -T -F none'
    '-o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none'
    '-o StrictHostKeyChecking=yes -o UserKnownHostsFile=known_hosts'
    '-o GlobalKnownHostsFile=none -o UpdateHostKeys=no'
    '-o ExitOnForwardFailure=yes -o ConnectTimeout=10'
    '-o ServerAliveInterval=30 -o ServerAliveCountMax=3'
    ('-i "{0}"' -f $key)
    $site.Tunnel
) -join ' '

function Get-HJTunnel {
    $rows = @(Get-NetTCPConnection -State Listen -LocalPort 28082 -ErrorAction SilentlyContinue)
    if ($rows.Count -eq 0) { return }
    $conflict = '本机端口 28082 已被其他进程占用或监听范围异常，未操作该进程。'
    if ($rows.Count -ne 1 -or $rows[0].LocalAddress -ne '127.0.0.1') { throw $conflict }
    $ownerId = $rows[0].OwningProcess
    $process = Get-Process -Id $ownerId
    # Hold a handle while checking the command line so a reused PID cannot target a different process.
    $null = $process.Handle
    if ($process.Path -ne $ssh) { throw $conflict }
    $command = (Get-CimInstance Win32_Process -Filter "ProcessId=$ownerId").CommandLine
    if ($command -ne ('"{0}" {1}' -f $ssh, $tunnelArgs) -and $command -ne "$ssh $tunnelArgs") {
        throw $conflict
    }
    return $process
}

function Test-HJSite {
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        try {
            $settings = Invoke-RestMethod -Uri "$base/api/v1/settings/public" -NoProxy `
                -MaximumRedirection 0 -TimeoutSec 4 -ErrorAction Stop
        } catch {
            if ($attempt -eq 4) { throw '无法通过管理隧道读取新站设置，请检查网络和云端服务。' }
            Start-Sleep -Milliseconds 800
            continue
        }
        if ($settings.data.site_name -cne 'Sub2API HJ') {
            throw '站点名称与 Sub2API HJ 不符，已取消打开后台。'
        }
        return
    }
}

if ($Action -eq 'Password') {
    if ([Console]::IsOutputRedirected -or [Console]::IsInputRedirected) {
        throw '初始密码仅允许在本机交互窗口查看。请双击“02-查看初始密码.cmd”。'
    }
    $secretPath = Join-Path $stateDir 'initial.dpapi'
    if (!(Test-Path -LiteralPath $secretPath -PathType Leaf)) { throw '未找到当前用户的初始密码文件。' }
    $secret = ConvertTo-SecureString ([IO.File]::ReadAllText($secretPath).Trim())
    try {
        [Console]::WriteLine('管理员邮箱  admin@hj.local')
        [Console]::WriteLine('初始密码    ' + [Net.NetworkCredential]::new('', $secret).Password)
        [Console]::WriteLine('此处仅显示初始密码，修改后请使用新密码。按任意键关闭。')
        $null = [Console]::ReadKey($true)
    } finally {
        $secret.Dispose()
        [Console]::Clear()
    }
    return
}

$tunnel = Get-HJTunnel
if ($Action -eq 'Stop') {
    if (!$tunnel) { Write-Host '本机管理隧道已关闭。'; return }
    if (!$tunnel.HasExited) { $tunnel.Kill() }
    if (!$tunnel.WaitForExit(5000)) { throw '等待本机隧道退出超时。' }
    Write-Host '已关闭本机管理隧道，云端服务继续运行。'
    return
}

$pin = Join-Path $stateDir 'known_hosts'
if (!(Test-Path -LiteralPath $pin) -or [IO.File]::ReadAllText($pin).Trim() -cne $site.KnownHost) {
    throw '主机公钥与部署记录不符或记录不存在，请核对站点配置。'
}
$started = $null
try {
    if (!$tunnel) {
        foreach ($file in @($ssh, $key, (Join-Path $stateDir 'known_hosts'))) {
            if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "缺少管理隧道文件 $file" }
        }
        $started = Start-Process -FilePath $ssh -ArgumentList $tunnelArgs -WorkingDirectory $stateDir `
            -PassThru -WindowStyle Hidden
        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 350
            if ($started.HasExited) { throw 'SSH 连接失败，请检查网络、主机指纹和隧道授权。' }
            $tunnel = Get-HJTunnel
        } until ($tunnel -or $timer.Elapsed.TotalSeconds -gt 20)
        if (!$tunnel -or $tunnel.Id -ne $started.Id) { throw '未能确认本次启动的管理隧道。' }
    }
    Test-HJSite
    if ($tunnel.HasExited) { throw '管理隧道已断开。' }
} catch {
    if ($started -and !$started.HasExited) { $started.Kill() }
    throw
}
Write-Host "Sub2API HJ  $adminUrl"
if (!$NoBrowser) { Start-Process -FilePath $adminUrl }
