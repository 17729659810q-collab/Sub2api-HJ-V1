#requires -Version 7.4
# 单一发放批次。只用标准 /keys 创建普通调用密钥。凭据只送往 HJ 现有的 SSH 管理隧道。
[CmdletBinding()]
param([switch]$Status,[switch]$DefaultEmail)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite -RequireGroup
$VerbosePreference='SilentlyContinue'
$DebugPreference='SilentlyContinue'
$ProgressPreference='SilentlyContinue'
$stateDir=$site.StateDir
$batch=Join-Path $stateDir 'TeamKeys\HJ-01'
$report=Join-Path $batch 'status.json'
$planPath=Join-Path $batch 'plan.json'
$groupId=$site.OpenAIGroupId
$groupName='OpenAI-托管'
$adminOrigin='http://127.0.0.1:28082'
$names=1..5 | ForEach-Object { '团队-{0:D2}' -f $_ }
$utf8=[Text.UTF8Encoding]::new($false)
function Save-HJText([string]$Path,[string]$Value) {
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    [IO.File]::WriteAllText($temp,$Value,$utf8)
    [IO.File]::Move($temp,$Path,$true)
}
function Set-HJStage([string]$Label) {
    $script:phase=$Label
    $summary=[ordered]@{
        batch='HJ-01'; stage=$Label; at=[datetimeoffset]::Now.ToString('o')
        issued=@($script:issued); available=$script:upstream; balance_check=$script:balanceState
        added_group=$script:granted; verification=$script:validation; http=$script:httpStatus
    }
    Save-HJText $report ($summary | ConvertTo-Json -Depth 4)
    Write-Host $Label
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
    return $r.data
}
function Save-HJMember($Item,[string]$Slot) {
    $dest=Join-Path $batch "$Slot.dpapi"
    $receipt=[ordered]@{
        id=[long]$Item.id; user_id=[long]$Item.user_id; name=$Item.name; key=$Item.key
        group_id=[long]$Item.group_id; quota=[decimal]$Item.quota
        created_at=([datetimeoffset]$Item.created_at).ToString('o')
        expires_at=([datetimeoffset]$Item.expires_at).ToString('o')
    }
    $secret=ConvertTo-SecureString ($receipt | ConvertTo-Json -Compress) -AsPlainText -Force
    try {
        $blob=ConvertFrom-SecureString $secret
        $proof=ConvertTo-SecureString $blob
        try {
            $decoded=[Net.NetworkCredential]::new('', $proof).Password | ConvertFrom-Json
            if ($decoded.key -cne $Item.key -or $decoded.name -cne $Item.name) { throw '本机校验失败' }
        } finally { $proof.Dispose() }
        if ([IO.File]::Exists($dest)) {
            $saved=ConvertTo-SecureString ([IO.File]::ReadAllText($dest).Trim())
            try {
                $prev=[Net.NetworkCredential]::new('',$saved).Password | ConvertFrom-Json
                if ($prev.id -ne $Item.id -or $prev.key -cne $Item.key) { throw '本机记录冲突' }
            } finally { $saved.Dispose() }
        } else { Save-HJText $dest $blob }
    } finally { $secret.Dispose() }
}
function Test-HJMember($Item, [string]$Label) {
    $start=[datetimeoffset]$Item.created_at
    $end=[datetimeoffset]$Item.expires_at
    if (!$Item.id -or $Item.name -cne $Label -or $Item.user_id -ne $me.id -or $Item.group_id -ne $groupId -or
        $Item.status -cne 'active' -or $Item.quota -ne 5 -or $Item.key -cnotmatch '^[A-Za-z0-9_-]{32,256}$' -or
        [math]::Abs(($end-$start).TotalHours-168) -gt 0.1 -or $end -le [datetimeoffset]::Now) {throw '密钥信息不符'}
}
function Get-HJNames {
    $result=Invoke-HJPanel ('keys?page_size=100&search='+[uri]::EscapeDataString('团队-'))
    if ($result.items -isnot [array] -or $result.total -gt $result.items.Count) { throw '请核对密钥列表' }
    return @($result.items | Where-Object { $_.name -in $names })
}
function Invoke-HJIssue {
    Set-HJStage '检查本机 HJ 管理隧道'
    & "$PSScriptRoot\HJ.ps1" -Action Admin -NoBrowser
    $port=@(Get-NetTCPConnection -State Listen -LocalPort 28082)
    if ($port.Count -ne 1 -or $port[0].LocalAddress -ne '127.0.0.1') { throw '隧道异常' }
    $script:tunnel=Get-Process -Id $port[0].OwningProcess
    $null=$script:tunnel.Handle
    if ($tunnel.Path -ne "$env:SystemRoot\System32\OpenSSH\ssh.exe") { throw '隧道异常' }
    $cmdline=(Get-CimInstance Win32_Process -Filter "ProcessId=$($tunnel.Id)").CommandLine
    if (!$cmdline.Contains($site.Tunnel) -or !$cmdline.Contains('-o StrictHostKeyChecking=yes')) { throw '隧道异常' }
    Set-HJStage '等待管理员登录'
    Write-Host '本批签发「团队-01」至「团队-05」，每把累计 5 USD、7 天。共用登录账号余额。' -ForegroundColor Cyan
    Write-Host '仅为签发账号补齐 OpenAI-托管 分组权限，不会充值或对外发送。'
    Write-Host '登录资料仅用于本次连接，不保存在磁盘。按 Ctrl+C 可取消。'
    $login='admin@hj.local'
    if (!$DefaultEmail) {
        $editable=(Read-Host '管理员邮箱（默认 admin@hj.local，直接回车即可）').Trim()
        if ($editable) { $login=$editable }
    }
    Write-Host "管理员邮箱  $login"
    while ($true) {
        $pwdInput=Read-Host '请输入当前 HJ 管理员密码，按回车登录并签发（空白退出）' -AsSecureString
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
    Set-HJStage '确认签发账号和托管分组'
    $me=Invoke-HJPanel 'auth/me'
    if (!$me.id -or $me.id -ne $auth.user.id -or $me.email -ne $login -or $me.role -ne 'admin' -or $me.status -ne 'active') { throw '账号不符' }
    $script:balanceState=if ($me.balance -le 0) {'empty'} elseif ($me.balance -lt 25) {'below_25'} else {'sufficient'}
    if ($me.balance -lt 25) { Write-Host "当前站内余额 $($me.balance) USD。五把密钥上限合计 25 USD，余额不足时调用会受限。" -ForegroundColor Yellow }
    $group=Invoke-HJPanel "admin/groups/$groupId"
    if ($group.name -cne $groupName -or $group.platform -cne 'openai' -or $group.status -ne 'active' -or $group.subscription_type -ne 'standard') {throw '分组不符'}
    $script:upstream=[int]$group.active_account_count
    Set-HJStage '检查同名密钥，防止重复签发'
    $existing=@(Get-HJNames)
    if (Test-Path -LiteralPath $planPath) {
        $plan=Get-Content -LiteralPath $planPath -Raw -Encoding utf8 | ConvertFrom-Json
        if ($plan.user_id -ne $me.id -or $plan.group_id -ne $groupId -or $plan.slots.Count -ne 5) { throw '批次不符' }
    } else {
        if ($existing.Count -or @(Get-ChildItem -LiteralPath $batch -Filter '*.dpapi').Count) { Set-HJStage '检测到同名密钥或已有本机文件，已停止'; return }
        $plan=[pscustomobject]@{user_id=$me.id;group_id=$groupId;start=[datetimeoffset]::UtcNow.ToString('o');slots=@(
            foreach($name in $names) { [pscustomobject]@{name=$name;op=[guid]::NewGuid().ToString();id=0;started=$false} }
        )}
        Save-HJText $planPath ($plan | ConvertTo-Json -Depth 4)
    }
    $available=@(Invoke-HJPanel 'groups/available' | Where-Object id -eq $groupId)
    if (!$available.Count) {
        Set-HJStage '为签发账号添加 OpenAI-托管 使用权限'
        $user=Invoke-HJPanel "admin/users/$($me.id)"
        if ($user.id -ne $me.id -or $user.role -ne 'admin' -or $null -eq $user.PSObject.Properties['allowed_groups']) { throw '账号信息不完整' }
        $allowed=@($user.allowed_groups | Where-Object {$_ -gt 0})
        if ($groupId -notin $allowed) {
            $null=Invoke-HJPanel "admin/users/$($me.id)" PUT @{allowed_groups=@($allowed + $groupId)}
            $script:granted=$true
        }
        if (!@(Invoke-HJPanel 'groups/available' | Where-Object id -eq $groupId).Count) {throw '分组权限未生效'}
    }
    $secrets=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($i in 0..4) {
        $slot=$plan.slots[$i]
        $label=$names[$i]
        $num=($i+1).ToString('D2')
        Set-HJStage "处理 $label"
        if ($slot.name -cne $label -or !$slot.op) {throw '批次不符'}
        $matched=@($existing | Where-Object name -ceq $label)
        if ($matched.Count -gt 1 -or ($matched.Count -and !$slot.started)) {throw '同名冲突'}
        if ($slot.id) {
            if ($matched.Count -ne 1 -or $matched[0].id -ne $slot.id) {throw '请核对已发密钥'}
            $item=$matched[0]
        } elseif ($matched.Count) {
            if ([datetimeoffset]$matched[0].created_at -lt ([datetimeoffset]$plan.start).AddMinutes(-2)) {throw '同名冲突'}
            $item=$matched[0]
        } else {
            $slot.started=$true
            Save-HJText $planPath ($plan | ConvertTo-Json -Depth 4)
            $item=Invoke-HJPanel 'keys' POST @{name=$label;group_id=$groupId;quota=5;expires_in_days=7} $slot.op
        }
        Test-HJMember $item $label
        if (!$secrets.Add($item.key)) {throw '检测到重复密钥'}
        $slot.id=$item.id
        Save-HJText $planPath ($plan | ConvertTo-Json -Depth 4)
        Save-HJMember $item $num
        $script:issued+=$label
    }
    Set-HJStage '回读服务器配置'
    $final=@(Get-HJNames)
    if ($final.Count -ne 5) {throw '数量不符'}
    foreach ($it in $final) {
        $slot=@($plan.slots | Where-Object id -eq $it.id)
        if ($slot.Count -ne 1 -or !$secrets.Contains($it.key)) {throw '回读校验失败'}
        Test-HJMember $it $slot[0].name
    }
    $script:validation='server_ok'
    Set-HJStage '核对五把令牌的只读用量接口'
    $checked=0
    foreach ($it in $final) {
        try {
            $usage=Invoke-RestMethod -Uri "$($site.Origin)/v1/usage" -Headers @{Authorization="Bearer $($it.key)"} -NoProxy -MaximumRedirection 0 -TimeoutSec 10 -SkipHttpErrorCheck -StatusCodeVariable usageCode
            if ($usageCode -eq 200 -and $usage.mode -eq 'quota_limited' -and $usage.quota.limit -eq 5 -and $usage.status -eq 'active') { $checked++ }
        } catch { continue }
    }
    $script:validation="server_ok, usage=$checked/5"
    Set-HJStage "已签发 5 把，已通过用量接口检查 $checked 把"
    Write-Host '请先确认五把令牌均通过核验，再双击 06-逐人分发令牌。' -ForegroundColor Green
}
if ($Status) {
    if (Test-Path -LiteralPath $report) {Get-Content -LiteralPath $report -Raw -Encoding utf8} else { Write-Output '尚未签发' }
    return
}
if (![Environment]::UserInteractive -or [Console]::IsOutputRedirected -or [Console]::IsInputRedirected) { throw '请在本机双击 05-签发团队令牌。' }
$Host.UI.RawUI.WindowTitle='HJ 团队令牌签发  |  HJ-01'
$script:phase='准备检查'
$script:issued=@()
$script:upstream=$null
$script:balanceState='unknown'
$script:validation='pending'
$script:granted=$false
$script:access=$null
$script:refresh=$null
$script:httpStatus=0
$lock=$null
try {
    [void][IO.Directory]::CreateDirectory($batch)
    $lock=[IO.File]::Open((Join-Path $batch 'lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    if ((Test-Path -LiteralPath $report) -and (Test-Path -LiteralPath $planPath)) {
        $last=Get-Content -LiteralPath $report -Raw -Encoding utf8 | ConvertFrom-Json
        $script:granted=[bool]$last.added_group
        $savedPlan=Get-Content -LiteralPath $planPath -Raw -Encoding utf8 | ConvertFrom-Json
        if ($savedPlan.group_id -ne $groupId) {throw '签发分组与原批次不符'}
        if ($last.verification -eq 'server_ok, usage=5/5' -and !(1..5 | Where-Object { ![IO.File]::Exists((Join-Path $batch ('{0:D2}.dpapi' -f $_))) })) {
            Write-Host '本批 5 把均已签发。请打开 06-逐人分发令牌。' -ForegroundColor Green
            return
        }
    }
    Invoke-HJIssue
} catch {
    $notice="未完成。步骤为「$phase」，HTTP $script:httpStatus，行 $($_.InvocationInfo.ScriptLineNumber)。"
    if ($lock) { Set-HJStage $notice } else { Write-Host '无法锁定本批次，请检查是否已打开签发窗口。' }
    Write-Host '已签发的密钥不会被重复创建。请核对状态再重试。' -ForegroundColor Yellow
} finally {
    if ($script:refresh) {
        try { $null=Invoke-HJPanel 'auth/logout' POST @{refresh_token=$script:refresh} }
        catch { Write-Host '临时登录会话退出未确认。' -ForegroundColor Yellow }
    }
    $script:refresh=$null
    $script:access=$null
    if ($lock) { $lock.Dispose() }
    [void](Read-Host '按回车关闭')
}
