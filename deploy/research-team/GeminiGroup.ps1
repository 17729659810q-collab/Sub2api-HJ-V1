#requires -Version 7.4
# 仅在审核列表中没有 Gemini 活跃分组时补建空的专属组。
[CmdletBinding()]
param([switch]$Status)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite
$VerbosePreference='SilentlyContinue'
$DebugPreference='SilentlyContinue'
$ProgressPreference='SilentlyContinue'
$adminOrigin='http://127.0.0.1:28082'
$dir=$site.StateDir
$report=Join-Path $dir 'gemini-group-check.json'
if ($Status) {
    if ([IO.File]::Exists($report)) { [IO.File]::ReadAllText($report) } else {Write-Output '尚未运行'}
    return
}
$script:access=$null
$script:refresh=$null
$script:httpStatus=0
$script:result=[ordered]@{stage='';at='';http=0;before=$null;created=$false;verified=$false;groups=@()}
function Set-HJStage([string]$label) {
    $script:result.stage=$label
    $script:result.at=[datetimeoffset]::Now.ToString('o')
    $script:result.http=$script:httpStatus
    $tmp=$report+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    [IO.File]::WriteAllText($tmp,($script:result | ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
    [IO.File]::Move($tmp,$report,$true)
    Write-Host $label
}
function Invoke-HJPanel([string]$Route, [string]$Method='GET', $Data=$null, [string]$Operation='') {
    if ($tunnel.HasExited) { throw '隧道已断开' }
    $headers=@{}
    if ($script:access) { $headers.Authorization="Bearer $script:access" }
    if ($Operation) { $headers['Idempotency-Key']=$Operation }
    $params=@{Uri="$adminOrigin/api/v1/$Route";Method=$Method;Headers=$headers;NoProxy=$true;TimeoutSec=20;MaximumRedirection=0;SkipHttpErrorCheck=$true}
    if ($null -ne $Data) {
        $params.ContentType='application/json; charset=utf-8'
        $params.Body=$Data | ConvertTo-Json -Depth 5 -Compress
    }
    $script:httpStatus=0
    $r=Invoke-RestMethod @params -StatusCodeVariable code
    $script:httpStatus=[int]$code
    if ($code -notin @(200,201) -or $null -eq $r.data) {throw '请求失败'}
    return ,$r.data
}

function Get-HJGeminiReviewGroups {
    $rows=Invoke-HJPanel 'admin/groups/all?platform=gemini'
    if ($rows -isnot [array]) {throw '未获得分组列表'}
    foreach($r in $rows){
        if ($r.platform -cne 'gemini' -or $r.status -cne 'active' -or !$r.id -or !$r.name) {throw '分组信息不完整'}
        $r
    }
}
function Sync-HJGeminiReview {
    $label='Gemini-托管'
    Set-HJStage '读取审核窗口的 Gemini 分组'
    $rows=@(Get-HJGeminiReviewGroups)
    $script:result.before=$rows.Count
    if ($rows.Count -eq 0) {
        $all=Invoke-HJPanel 'admin/groups/all?include_inactive=true'
        if ($all -isnot [array]) {throw '未获得全部分组'}
        $same=@($all | Where-Object { $_.name -eq $label -or ($_.platform -eq 'gemini' -and $_.status -eq 'active') })
        if ($same.Count) {
            Set-HJStage '已有同名或已启用分组，未改动原配置。请在分组管理中检查状态。'
            return
        }
        Set-HJStage '创建 Gemini-托管 专属分组'
        $params=@{
            name=$label; platform='gemini'; is_exclusive=$true; subscription_type='standard'
            rate_multiplier=1.0; long_context_pricing_enabled=$true; copy_accounts_from_group_ids=@()
            allow_batch_image_generation=$false; image_rate_multiplier=1.0; mcp_xml_inject=$true
        }
        $added=Invoke-HJPanel 'admin/groups' POST $params ([guid]::NewGuid().ToString())
        if (!$added.id) { throw '未收到分组编号' }
        $script:result.created=$true
        Set-HJStage '重新读取审核列表'
        $rows=@(Get-HJGeminiReviewGroups)
        $match=@($rows | Where-Object {
            $_.id -eq $added.id -and $_.name -ceq $label -and $_.is_exclusive -eq $true -and
            $_.subscription_type -eq 'standard' -and $_.rate_multiplier -eq 1
        })
        if ($match.Count -ne 1) {throw '未在审核列表确认新组'}
    }
    $script:result.groups=@($rows | Select-Object id,name,platform,status,rate_multiplier,is_exclusive,subscription_type,allow_image_generation,allow_batch_image_generation)
    $script:result.verified=$true
    Set-HJStage '验证通过。请取消原审核弹窗，重新点击 Gemini 账号的「审核」。'
    foreach ($r in $rows) { Write-Host "可选分组  $($r.name)（ID $($r.id)）" -ForegroundColor Green }
}
function Start-HJGeminiCheck {
    Set-HJStage '正在确认管理隧道'
    & "$PSScriptRoot\HJ.ps1" -Action Admin -NoBrowser
    $port=@(Get-NetTCPConnection -State Listen -LocalPort 28082)
    if ($port.Count -ne 1 -or $port[0].LocalAddress -ne '127.0.0.1') { throw '隧道异常' }
    $script:tunnel=Get-Process -Id $port[0].OwningProcess
    $null=$script:tunnel.Handle
    if ($tunnel.Path -ne "$env:SystemRoot\System32\OpenSSH\ssh.exe") { throw '隧道异常' }
    $cmdline=(Get-CimInstance Win32_Process -Filter "ProcessId=$($tunnel.Id)").CommandLine
    if (!$cmdline.Contains($site.Tunnel) -or !$cmdline.Contains('-o StrictHostKeyChecking=yes')) { throw '隧道异常' }
    $login='admin@hj.local'
    Set-HJStage '等待管理员登录'
    Write-Host '管理员  admin@hj.local' -ForegroundColor Cyan
    Write-Host '若缺少可选组，则创建 Gemini-托管 专属分组，标准余额计费，倍率 1。'
    Write-Host '不审批申请，不修改成员权限，不保存登录密码。'
    while ($true) {
        $pwdInput=Read-Host '请输入当前 HJ 管理员密码，按回车检查并补齐 Gemini 分组（空白退出）' -AsSecureString
        try {
            if (!$pwdInput.Length) { Set-HJStage '已取消登录';return }
            Set-HJStage '正在登录'
            $auth=Invoke-HJPanel 'auth/login' POST @{email=$login;password=[Net.NetworkCredential]::new('', $pwdInput).Password}
            break
        } catch {
            if ($script:httpStatus -ne 401) { throw }
            Set-HJStage '账号或密码不匹配，可以重新输入密码'
        } finally { $pwdInput.Dispose() }
    }
    if ($auth.requires_2fa) {
        Set-HJStage '等待 HJ 二次验证'
        $otp=Read-Host '六位动态验证码' -AsSecureString
        try { $auth=Invoke-HJPanel 'auth/login/2fa' POST @{temp_token=$auth.temp_token;totp_code=[Net.NetworkCredential]::new('',$otp).Password} }
        finally { $otp.Dispose() }
    }
    $script:refresh=$auth.refresh_token
    $script:access=$auth.access_token
    if (!$access -or $auth.user.role -ne 'admin') { throw '需管理员登录' }
    Set-HJStage '核对管理员身份'
    $me=Invoke-HJPanel 'auth/me'
    if (!$me.id -or $me.id -ne $auth.user.id -or $me.email -ne $login -or $me.role -ne 'admin' -or $me.status -ne 'active') { throw '账号不符' }
    Sync-HJGeminiReview
}
if (![Environment]::UserInteractive -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { throw '请使用本机 07 号入口' }
$Host.UI.RawUI.WindowTitle='HJ | Gemini 调度分组'
$lock=$null
try {
    $lock=[IO.File]::Open((Join-Path $dir 'gemini-group-check.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    Start-HJGeminiCheck
} catch {
    if ($lock) {Set-HJStage "未完成，步骤为「$($script:result.stage)」，HTTP $script:httpStatus，行 $($_.InvocationInfo.ScriptLineNumber)。"}
    else { Write-Host '请检查是否已打开 07 号窗口。' }
} finally {
    if ($refresh) {
        try { $null=Invoke-HJPanel 'auth/logout' POST @{refresh_token=$refresh} }
        catch {Write-Host '临时会话退出未确认。'}
    }
    $script:access=$null
    $script:refresh=$null
    if ($lock) { $lock.Dispose() }
    [void](Read-Host '按回车关闭')
}
