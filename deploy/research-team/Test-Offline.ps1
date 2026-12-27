#requires -Version 7.4
# No SSH, network, real credentials or site.local.json needed.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Site.ps1"
foreach ($scriptFile in Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.ps1') {
    $issues = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($scriptFile.FullName,[ref]$null,[ref]$issues)
    if ($issues.Count) { throw "$($scriptFile.Name) $($issues.Message)" }
}
$bash = Join-Path (Split-Path (Split-Path (Get-Command git.exe).Source)) 'usr\bin\sh.exe'
if (!(Test-Path -LiteralPath $bash)) { throw '离线测试需要 Git for Windows 自带的 Bash。' }
$temp = [IO.Path]::GetTempFileName()
function Confirm-Rejected($Data, [switch]$RequireGroup) {
    $Data | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding utf8
    try { $null = Get-HJSite -Path $temp -RequireGroup:$RequireGroup } catch { return }
    throw '校验接受了无效配置。'
}
try {
    $sample = Get-Content "$PSScriptRoot\site.example.json" -Raw | ConvertFrom-Json -AsHashtable
    Confirm-Rejected $sample
    $sample.HostKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI' + ('A' * 43)
    Confirm-Rejected $sample -RequireGroup
    $default = Get-HJSite -Path $temp
    if ($default.KnownHost -cne "192.0.2.10 $($sample.HostKey)") { throw '默认端口主机记录错误。' }
    $sample.SshPort = 2222
    $sample.OpenAIGroupId = 9
    $sample | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding utf8
    $testSite = Get-HJSite -Path $temp -RequireGroup
    if ($testSite.KnownHost -cne "[192.0.2.10]:2222 $($sample.HostKey)" -or
        $testSite.StateDir -eq $default.StateDir -or $testSite.OpenAIGroupId -ne 9 -or
        $testSite.Origin -cne 'https://192.0.2.10:8443' -or
        $testSite.Tunnel -cne '-L 127.0.0.1:28082:127.0.0.1:18082 -p 2222 hjaccess@192.0.2.10') {
        throw '自定义站点参数没有正确生效。'
    }
    foreach ($bad in @(
        @{ Server = '192.0.2.10/24' }, @{ Server = '192.0.2.010' }, @{ Server = '0x7f000001' },
        @{ SshPort = 0 }, @{ SshPort = 65536 }, @{ SshPort = '22' },
        @{ HostKey = $sample.HostKey + [char]10 }, @{ OpenAIGroupId = -1 }
    )) {
        $case = [hashtable]::new($sample)
        foreach ($k in $bad.Keys) { $case[$k] = $bad[$k] }
        Confirm-Rejected $case
    }
    foreach ($name in 'inspect.sh','provision.sh','refresh-cert.sh','Caddyfile','hj-edge.service','hj-app.service') {
        $body = Read-HJTemplate $name $testSite
        if ($body.Contains('__HJ_IPV4__') -or ($name -ne 'hj-app.service' -and !$body.Contains($testSite.Server))) {
            throw "模板替换失败 $name"
        }
        if ($name.EndsWith('.sh')) {
            [IO.File]::WriteAllText($temp, $body)
            & $bash -n $temp
            if ($LASTEXITCODE) { throw "Bash 语法错误 $name" }
        }
    }
    Write-Host '通过离线检查，已验证 PowerShell 语法、站点参数、模板渲染和 Bash 语法。'
} finally {
    [IO.File]::Delete($temp)
}
