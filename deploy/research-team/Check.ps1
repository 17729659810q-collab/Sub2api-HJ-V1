#requires -Version 7.4
param([switch]$IncludeAdmin)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite
$origin=$site.Origin
function Test-HJEndpoint([string]$Site,[string]$Path,[int]$Expected) {
    $r=Invoke-WebRequest -NoProxy -Uri "$Site$Path" -TimeoutSec 12 -SkipHttpErrorCheck -MaximumRedirection 0
    $code=[int]$r.StatusCode
    if ($code -ne $Expected) {throw "$Path 返回 HTTP $code，预期为 $Expected。"}
    if ($Path -eq '/health' -and ($r.Content | ConvertFrom-Json).status -ne 'ok') {throw '服务健康检查未通过。'}
    if ($Path -eq '/api/v1/settings/public') {
        $s=($r.Content|ConvertFrom-Json).data
        Write-Host "站点 $($s.site_name)    允许自助注册 $($s.registration_enabled)"
    }
    Write-Host "$code  $Path"
}
Write-Host "成员站  $origin"
foreach ($path in @('/health','/login','/supplier','/api/v1/settings/public')) {Test-HJEndpoint $origin $path 200}
foreach ($path in @('/v1/models','/api/v1/supplier/summary')) {Test-HJEndpoint $origin $path 401}
foreach ($path in @('/admin/suppliers','/api/v1/admin/suppliers/model-costs','/setup')) {Test-HJEndpoint $origin $path 404}
if ($IncludeAdmin) {
    $local='http://127.0.0.1:28082'
    Write-Host "管理隧道  $local"
    Test-HJEndpoint $local '/health' 200
    Test-HJEndpoint $local '/admin/suppliers' 200
    Test-HJEndpoint $local '/api/v1/admin/suppliers/model-costs' 401
}
Write-Host '页面、接口和访问限制检查通过。此次检查没有发起模型调用。' -ForegroundColor Green
