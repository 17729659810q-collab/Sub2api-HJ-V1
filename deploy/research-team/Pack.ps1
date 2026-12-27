#requires -Version 7.4
param([switch]$SignalReady, [switch]$Resume)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite
$state = $site.StateDir
$build = Join-Path $state 'build'
$source = (Resolve-Path "$PSScriptRoot\..\..\backend").Path
$target = Join-Path $source 'bin\sub2api-hj-linux-amd64'
$staging = Join-Path $build 'linux'
$encoding = [Text.UTF8Encoding]::new($false)
if (!(Test-Path -LiteralPath $target) -or !(Test-Path -LiteralPath "$target.txt")) {
    throw '缺少 Linux 构建产物，请先运行 Build.ps1。'
}
$sha = git -C $source rev-parse --verify HEAD
if ($LASTEXITCODE) { throw '无法确定源码版本。' }
$hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
$version = "Git HEAD  $sha" + [char]10 + "SHA256  $hash  sub2api"
if ([IO.File]::ReadAllText("$target.txt").Replace([string][char]13,'').Trim() -cne $version) {
    throw '二进制校验失败或源码版本已变化，请核对版本后重新构建。恢复时须使用首次安装的构建产物。'
}
[void][IO.Directory]::CreateDirectory($staging)
[void][IO.Directory]::CreateDirectory("$state\session")
$files = @('Caddyfile', 'provision.sh', 'refresh-cert.sh', 'hj-app.service', 'hj-edge.service')
$shfmt = Get-Command shfmt.exe -ErrorAction SilentlyContinue
$gitShell = Join-Path (Split-Path (Split-Path (Get-Command git.exe).Source)) 'usr\bin\sh.exe'
foreach ($name in $files) {
    $body = Read-HJTemplate $name $site
    [IO.File]::WriteAllText("$staging\$name", $body, $encoding)
    if ($name.EndsWith('.sh')) {
        if ($shfmt) { & $shfmt.Source -ln bash "$staging\$name" | Out-Null }
        elseif (Test-Path -LiteralPath $gitShell) { & $gitShell -n "$staging\$name" }
        else { throw '需要 Git for Windows 的 Bash 或 PATH 中的 shfmt.exe。' }
        if ($LASTEXITCODE) { throw "语法检查未通过 $name" }
    }
}
[IO.File]::WriteAllText("$staging\SOURCE.txt", $version + [char]10, $encoding)
$files += 'SOURCE.txt'
$archive = "$build\hj-resume.tar.gz"
if (!$Resume) {
    $archive = "$build\hj-v1-linux-amd64.tar.gz"
    Copy-Item -LiteralPath $target -Destination "$staging\sub2api" -Force
    $files += 'sub2api'
}
# Include only the resources needed by the deployment, even in a non-clean checkout.
tar.exe -czf $archive -C $staging @files -C $source resources/model-pricing/model_prices_and_context_window.json
if ($LASTEXITCODE) { throw '打包失败' }
$sum=(Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
$encoded=[Convert]::ToBase64String([IO.File]::ReadAllBytes($archive),[Base64FormattingOptions]::InsertLineBreaks).Replace([string][char]13,'')
$bootstrap=@'
set -Eeuo pipefail
umask 077
work=$(mktemp -d /var/tmp/hj-transfer.XXXXXXXX)
trap 'cd /; if [[ $work == /var/tmp/hj-transfer.???????? ]]; then rm -rf -- "$work"; fi' EXIT
cd "$work"
echo HJ_RECEIVING
base64 -d > bundle.tgz <<'DATA_HJ'
__DATA__
DATA_HJ
echo '__SUM__  bundle.tgz' | sha256sum -c -
tar -xzf bundle.tgz --no-same-owner
__RESUME__
echo '__BINARY__  sub2api' | sha256sum -c -
echo HJ_VERIFIED
bash -n provision.sh
bash provision.sh __MODE__ <<'AUTH_HJ'
__HJ_PASS__
__HJ_PUB__
AUTH_HJ
'@
$payload="# HJ target $($site.Origin)" + [char]10 + $bootstrap.Replace([string][char]13,'').Replace('__SUM__',$sum).Replace('__BINARY__',$hash).Replace('__DATA__',$encoded)+[char]10
if ($Resume) {
    $payload=$payload.Replace('__RESUME__','cp /opt/sub2api-hj/sub2api ./sub2api').Replace('__MODE__','resume')
    $ready="$state\session\resume.ready"
    $destination="$state\session\resume.sh"
} else {
    $payload=$payload.Replace('__RESUME__','').Replace('__MODE__','install')
    $ready="$state\session\deploy.ready"
    $destination="$build\install.sh"
}
[IO.File]::WriteAllText("$destination.tmp",$payload,$encoding)
[IO.File]::Move("$destination.tmp",$destination,$true)
$digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoding.GetBytes($payload)))
[IO.File]::WriteAllText("$destination.sha256",$digest,$encoding)
Write-Host "Bundle SHA256 $sum"
Write-Host "安装文件 $destination"
if ($SignalReady) {
    [IO.File]::WriteAllText("$ready.tmp",$digest,$encoding)
    [IO.File]::Move("$ready.tmp",$ready)
}
