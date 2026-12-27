#requires -Version 7.4
# Build the same embedded frontend and pure Go binary as the repository Dockerfile.
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path "$PSScriptRoot\..\..").Path
$sha = git -C $repo rev-parse --verify HEAD
if ($LASTEXITCODE) { throw '请在 Git 工作区内构建。' }
$bin = Join-Path $repo 'backend\bin'
[void][IO.Directory]::CreateDirectory($bin)
$target = Join-Path $bin 'sub2api-hj-linux-amd64'
Push-Location "$repo\frontend"
try {
    pnpm.cmd install --frozen-lockfile
    if ($LASTEXITCODE) { throw '前端依赖安装失败。' }
    pnpm.cmd run build
    if ($LASTEXITCODE -or !(Test-Path "$repo\backend\internal\web\dist\index.html")) { throw '前端构建失败。' }
} finally { Pop-Location }

$original = $env:GOOS, $env:GOARCH, $env:CGO_ENABLED
Push-Location "$repo\backend"
try {
    $env:GOOS = 'linux'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $version = (Get-Content -LiteralPath 'cmd\server\VERSION' -Raw).Trim()
    $date = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $flags = "-s -w -X main.Version=$version -X main.Commit=$sha -X main.Date=$date -X main.BuildType=release"
    go.exe build -tags embed -trimpath -ldflags $flags -o $target ./cmd/server
    if ($LASTEXITCODE) { throw '后端构建失败。' }
    $hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
    Set-Content -LiteralPath "$target.txt" -Encoding ascii -Value @("Git HEAD  $sha", "SHA256  $hash  sub2api")
    Write-Host "Linux amd64  $target"
} finally {
    $env:GOOS, $env:GOARCH, $env:CGO_ENABLED = $original
    Pop-Location
}
