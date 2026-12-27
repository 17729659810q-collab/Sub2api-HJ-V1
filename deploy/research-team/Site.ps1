#requires -Version 7.4
# Read data only. Never dot-source site-specific settings.
function Get-HJSite {
    param(
        [string]$Path = (Join-Path $PSScriptRoot 'site.local.json'),
        [switch]$RequireGroup
    )
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw '请复制 site.example.json 为 site.local.json，按 README 填写站点参数。'
    }
    try {
        $config = Get-Content -Raw -LiteralPath $Path -Encoding utf8 | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    } catch { throw '站点配置不是有效的 JSON。' }
    $ip = $config.Server
    $port = $config.SshPort
    $key = $config.HostKey
    $group = $config.OpenAIGroupId
    $addr = $null
    if ($ip -isnot [string] -or ![Net.IPAddress]::TryParse($ip, [ref]$addr) -or
        $addr.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or $addr.ToString() -cne $ip) {
        throw 'Server 应是标准点分十进制 IPv4 地址。'
    }
    if ($port -isnot [long] -or $port -lt 1 -or $port -gt 65535) {
        throw 'SshPort 应为 1 到 65535 的整数。'
    }
    if ($key -isnot [string] -or $key -cnotmatch '\Assh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}\z') {
        throw 'HostKey 需填写已核实的完整 ssh-ed25519 主机公钥，去掉末尾备注。'
    }
    if ($group -isnot [long] -or $group -lt 0 -or ($RequireGroup -and !$group)) {
        throw '请将 OpenAIGroupId 设为本站 OpenAI-托管 分组的数字 ID。不签发团队令牌时可填 0。'
    }
    $hostLabel = if ($port -eq 22) { $ip } else { '[{0}]:{1}' -f $ip, $port }
    [pscustomobject]@{
        Server = $ip
        SshPort = $port
        KnownHost = "$hostLabel $key"
        StateDir = Join-Path $env:LOCALAPPDATA "Sub2HJ-Research\$ip-$port"
        Origin = "https://$($ip):8443"
        Tunnel = "-L 127.0.0.1:28082:127.0.0.1:18082 -p $port hjaccess@$ip"
        OpenAIGroupId = $group
    }
}

function Read-HJTemplate {
    param([string]$Name, $Site)
    $body = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $Name))
    return $body.Replace([string][char]13, '').Replace('__HJ_IPV4__', $Site.Server)
}
