param(
    [Parameter(Mandatory)] [string] $Dotnet,
    [Parameter(Mandatory)] [string] $Upstream,
    [Parameter(Mandatory)] [string] $Ipa,
    [Parameter(Mandatory)] [string] $GameCache,
    [string] $TenWinCorpus
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
$coreRevision = (Get-Content -LiteralPath (Join-Path $root 'src/CatalogCore/upstream-revision.txt') -Raw).Trim()
$revision = git -C $Upstream rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $revision -ne $coreRevision) {
    throw "检出共享 Core 版本 $coreRevision 后重试。"
}
if (git -C $Upstream status --porcelain --untracked-files=no) {
    throw '共享 Core 工作区有未提交改动。'
}
$Upstream = (Resolve-Path -LiteralPath $Upstream).Path
$out = Join-Path $root 'out'
$work = Join-Path $out ('build-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $work | Out-Null

$wasm = Join-Path $work 'wasm'
$project = Join-Path $root 'src/CatalogCore/CatalogCore.csproj'
& $Dotnet publish $project -c Release -o $wasm "-p:UpstreamRoot=$Upstream" '-p:UsingBrowserRuntimeWorkload=false'
if ($LASTEXITCODE -ne 0) { throw '共享 Core 构建失败。' }

$panel = Join-Path $work 'panel'
python -B (Join-Path $PSScriptRoot 'export_catalog.py') $Ipa $GameCache $panel $Upstream
if ($LASTEXITCODE -ne 0) { throw '图鉴资源导出失败。' }
Copy-Item -Path (Join-Path $root 'src/panel/*') -Destination $panel
$bundledCorpus = Join-Path $panel 'ten-win-builds.json'
if ($TenWinCorpus) {
    Copy-Item -LiteralPath $TenWinCorpus -Destination $bundledCorpus
} else {
    Invoke-WebRequest -Uri 'https://cdn.bazaarplusplus.com/metrics/v6/builds/latest.json' -OutFile $bundledCorpus
}
$framework = Join-Path $panel '_framework'
New-Item -ItemType Directory -Path $framework | Out-Null
Get-ChildItem -LiteralPath (Join-Path $wasm 'wwwroot/_framework') -File |
    Where-Object {
        $_.Extension -notin '.br', '.gz' -and
        $_.Name -notlike 'icudt_EFIGS*' -and
        $_.Name -notlike 'icudt_no_CJK*'
    } | Copy-Item -Destination $framework
Copy-Item -LiteralPath (Join-Path $Upstream 'LICENSE') -Destination (Join-Path $panel 'BazaarPlusPlus-LICENSE.txt')
python -B (Join-Path $PSScriptRoot 'panel_manifest.py') $panel $revision
if ($LASTEXITCODE -ne 0) { throw '图鉴构建输入记录失败。' }
Write-Output $panel
