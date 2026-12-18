<#
.SYNOPSIS
    检查并更新 scoop-bucket 的 manifest —— 只查版本、只写 version / url。

.DESCRIPTION
    脚本不内置任何应用清单或下载网址，所有数据都来自 $PSScriptRoot/bucket/*.json：

    软件列表   = bucket 目录下每个 *.json 的文件名（增删软件 = 增删文件）
    版本来源   = ① checkver.url + checkver.regex：抓该页面、用正则取版本号（非 GitHub 软件）
                   若另有 checkver.replace，则用它在正则匹配串上套用 .NET 替换模板
                   （模板里写 ${组名}），把捕获内容重排成期望格式，例构建号 2041009 -> 2.41.9
                   若另有 checkver.url_regex，则用其命名组直接算下载地址：默认取 (?<url>...)，
                   也可配 checkver.url_template（模板里写 ${组名}）拼稳定直链；
                   checkver.method / body 可指定 POST（部分接口只收 POST）
                   若同时有 "checkver.redirect": true，则把该地址当作重定向入口：
                   只请求响应头（HEAD，不下载正文），逐跳跟随最多 5 次 Location，
                   再在最终地址上用同一个 regex 提取版本号
                 ② 否则用 checkver.github / homepage 推断 GitHub owner/repo，查 releases/latest
    更新网址   = manifest 里每一个 "url" 字段（含 architecture.*.url），
                 由「旧 url + 旧 version」自动推导模板（"extract_dir" 里的版本号同步替换）：
                   版本号原串      -> $version
                   版本号去分隔符  -> $cleanVersion   例 1.2.3 -> 123
                 再用新版本展开，逐行写回，顺序与文件里出现顺序一致。

    全程零下载、不计算、不写入任何 hash。Scoop 安装时若 manifest 无 hash，
    check_hash 会打印一条警告并直接 return $true，不阻断安装。

    脚本会顺带删除 manifest 里残留的 "hash" 行，避免版本变了 hash 还停在旧值导致
    安装校验失败。其余字段逐行保留，不重新序列化 JSON，行尾统一 LF。

    也不用 Scoop 自带的 checkver -Update：它会通过 autoupdate 自动写回 hash。

    新增软件只需在 bucket/ 放一个标准 manifest（version + url，再加 checkver.github /
    homepage 或 checkver.url + checkver.regex 之一）。若某软件 url 里根本找不到版本号
    （例如固定下载地址），脚本会跳过该应用并给出警告，不会写坏 manifest。

    网络说明：脚本直连目标地址，不内置任何镜像或代理。需要代理时由 curl 自身读取
    HTTPS_PROXY / https_proxy 环境变量；GitHub token 从 SCOOP_GH_TOKEN 或 GH_TOKEN 读取，
    且只随原地址发给 api.github.com。

.PARAMETER App
    只处理指定应用（按 manifest 文件名，不带 .json），可传多个；默认处理 bucket 目录下全部应用。

.PARAMETER Check
    只对比 当前版本 -> 最新版本，不写文件。

.PARAMETER Force
    即使版本相同也重写 url（用于清理旧 hash 行或修正 URL）。

.PARAMETER SkipUrlCheck
    跳过“新下载地址可用性探测”。默认写回前会先探一次推导出的新 url：官方常常先改
    版本号、后传安装包，直接写回会得到一个 404 直链，导致 scoop install 失败。
    探测只发 Range 1 字节请求，不下载正文。

.EXAMPLE
    .\update.ps1 -Check

.EXAMPLE
    .\update.ps1                  有新版本时只写 version/url，不提交

.EXAMPLE
    .\update.ps1 -App <应用名> -Force
#>
[CmdletBinding()]
param(
    [string[]] $App = @(),
    [switch] $Check,
    [switch] $Force,
    [switch] $SkipUrlCheck
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# 跨平台：Windows PowerShell 5.1 没有 $IsWindows，PowerShell 7+ 有
$script:IsWin = if (Get-Variable -Name IsWindows -Scope Global -ErrorAction SilentlyContinue) { $IsWindows } else { $true }
$script:Curl = if ($script:IsWin) { 'curl.exe' } else { 'curl' }
$script:NullDevice = if ($script:IsWin) { 'NUL' } else { '/dev/null' }

$BucketDir = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'bucket')).Path
$ApiBase   = 'https://api.github.com/repos'

# GitHub API 偶发 504：缓存上次成功的 tag_name，失败时降级使用（会明确警告）
$CacheDir = Join-Path ([IO.Path]::GetTempPath()) 'scoop-bucket'
$ReleaseCachePath = Join-Path $CacheDir 'release-cache.json'
$script:ReleaseCache = @{}
$script:ReleaseCacheDirty = $false
if (Test-Path -LiteralPath $ReleaseCachePath) {
    try {
        $cached = [System.IO.File]::ReadAllText($ReleaseCachePath) | ConvertFrom-Json
        foreach ($prop in $cached.PSObject.Properties) { $script:ReleaseCache[$prop.Name] = $prop.Value }
    } catch { }
}

function Get-ManifestInfo {
    param([string] $Path)

    $j = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if (!$j.version) { throw "缺少 version: $Path" }

    # 非 GitHub 软件：checkver.url + checkver.regex（Scoop 标准 checkver 字段）。
    # 抓版本页，用正则的 version 命名组（或第一个捕获组）取版本号。
    $cvUrl   = "$($j.checkver.url)"
    $cvRegex = "$($j.checkver.regex)"
    if ($cvUrl -and $cvRegex) {
        return [pscustomobject]@{
            Version    = "$($j.version)"
            Repo       = $null
            VersionUrl = $cvUrl
            Regex      = $cvRegex
            UrlRegex   = "$($j.checkver.url_regex)"
            UrlTemplate = "$($j.checkver.url_template)"
            CurrentUrl = "$($j.url)"
            Method     = "$($j.checkver.method)"
            Body       = "$($j.checkver.body)"
            Redirect   = ($j.checkver.redirect -eq $true)
            Replace    = "$($j.checkver.replace)"
        }
    }

    $homeUrl = "$($j.checkver.github)"
    if (!$homeUrl) { $homeUrl = "$($j.homepage)" }
    $h = ("$homeUrl").TrimEnd('/') -replace '\.git$', ''
    if ($h -match 'github\.com[/:](?<owner>[^/]+)/(?<repo>[^/]+)$') {
        $repo = "$($Matches['owner'])/$($Matches['repo'])"
    } else {
        throw "无法推断版本来源（需要 checkver.url + checkver.regex 或 GitHub 仓库）: $Path"
    }

    return [pscustomobject]@{
        Version    = "$($j.version)"
        Repo       = $repo
        VersionUrl = $null
        Regex      = $null
        UrlRegex   = ''
        UrlTemplate = ''
        CurrentUrl = ''
        Method     = 'GET'
        Body       = ''
        Redirect   = $false
        Replace    = ''
    }
}

function ConvertTo-VersionTemplate {
    param([string] $Url, [string] $Version)

    $clean = $Version -replace '[._-]', ''
    $template = $Url.Replace($Version, '$version')
    if ($clean -and $clean -ne $Version) {
        $template = $template.Replace($clean, '$cleanVersion')
    }
    return $template
}

function Expand-VersionTemplate {
    param([string] $Template, [string] $Version)

    $clean = $Version -replace '[._-]', ''
    return $Template.Replace('$cleanVersion', $clean).Replace('$version', $Version)
}

function Invoke-ResilientFetch {
    <#
    单次 curl 请求：Validator 决定响应是否真的可用（避免拿到 HTML/占位文本被当成成功）。
    代理不写死在脚本里，由 curl 自身读取 HTTPS_PROXY / https_proxy 环境变量。
    GitHub token 只随原地址发给 api.github.com。
    #>
    param(
        [Parameter(Mandatory)] [string] $Uri,
        [string[]] $CurlArgs = @(),
        [switch] $Auth,
        [scriptblock] $Validator,
        [int] $TimeoutSec = 12
    )

    $argsLocal = @('-sS', '-L', '-m', "$TimeoutSec") + $CurlArgs
    if ($Auth) {
        $token = $env:SCOOP_GH_TOKEN
        if (!$token) { $token = $env:GH_TOKEN }
        if ($token) { $argsLocal += @('-H', "Authorization: Bearer $token") }
    }
    $argsLocal += $Uri

    $out = & $script:Curl @argsLocal 2>$null
    $ok = ($LASTEXITCODE -eq 0)
    if ($ok -and $Validator) {
        try { $ok = [bool](& $Validator $out) } catch { $ok = $false }
    }
    return [pscustomobject]@{ OK = $ok; Lines = $out }
}

function Test-DownloadUrl {
    <#
    只判断“这个直链现在能不能下”，不下载正文。
    注意不能只用 HEAD：部分 CDN 对不存在的路径也回 200，
    只有真正带 Range 的 GET 才露出真面目（存在 → 206 + 1 字节；不存在 → 302/4xx）。
    --max-filesize 兜底，防止服务器忽略 Range 时把整个文件拉下来。
    #>
    param([string] $Uri, [int] $TimeoutSec = 20)

    $out = & $script:Curl -sS -L -r 0-0 -o $script:NullDevice --max-filesize 1048576 -m $TimeoutSec -w '%{http_code} %{size_download}' $Uri 2>$null
    if ($LASTEXITCODE -ne 0 -or !$out) { return $false }
    $parts = "$out".Trim() -split '\s+'
    $code = $parts[0]
    $size = 0
    if ($parts.Count -gt 1) { [void][int]::TryParse($parts[1], [ref]$size) }
    if ($code -eq '206' -and $size -gt 0) { return $true }
    if ($code -eq '200' -and $size -gt 0) { return $true }
    return $false
}

function Get-ProspectiveUrls {
    <#
    按 Update-ManifestFile 同样的规则，算出写回后 manifest 里会出现的下载地址，
    供写回前做可用性探测。固定直链（url 里没有版本号）不参与探测。
    #>
    param(
        [string] $Path,
        [string] $OldVersion,
        [string] $NewVersion,
        [string] $NewDownloadUrl = ''
    )

    $j = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
    $raw = [System.Collections.Generic.List[string]]::new()
    if ($j.url) { [void]$raw.Add("$($j.url)") }
    if ($j.architecture) {
        foreach ($a in $j.architecture.PSObject.Properties) {
            if ("$($a.Value.url)") { [void]$raw.Add("$($a.Value.url)") }
        }
    }

    $urls = [System.Collections.Generic.List[string]]::new()
    foreach ($u in $raw) {
        if ($NewDownloadUrl) { [void]$urls.Add($NewDownloadUrl); break }
        $tpl = ConvertTo-VersionTemplate -Url $u -Version $OldVersion
        if (!$tpl.Contains('$version') -and !$tpl.Contains('$cleanVersion')) { continue }
        [void]$urls.Add((Expand-VersionTemplate -Template $tpl -Version $NewVersion))
    }
    return $urls.ToArray()
}

function Get-LatestRelease {
    param([string] $Repo)

    $uri = "$ApiBase/$Repo/releases/latest"
    $curlArgs = @(
        '-f',
        '-H', 'User-Agent: scoop-bucket-update/1.0',
        '-H', 'Accept: application/vnd.github+json',
        '-H', 'X-GitHub-Api-Version: 2022-11-28'
    )
    $validator = {
        param([string[]] $lines)
        try {
            $r = ($lines -join "`n") | ConvertFrom-Json
            return [bool] $r.tag_name
        } catch { return $false }
    }
    $res = Invoke-ResilientFetch -Uri $uri -CurlArgs $curlArgs -Auth -Validator $validator
    if ($res.OK) {
        $release = ($res.Lines -join "`n") | ConvertFrom-Json
        $script:ReleaseCache[$Repo] = [pscustomobject]@{
            fetched  = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            tag_name = $release.tag_name
        }
        $script:ReleaseCacheDirty = $true
        return $release
    }

    # 降级：API 连续失败时用上次成功的版本号，结果可能滞后，但不会写坏 manifest
    if ($script:ReleaseCache.ContainsKey($Repo)) {
        $fallback = $script:ReleaseCache[$Repo]
        Write-Warning "GitHub API 不可用，$Repo 改用 $($fallback.fetched) 的缓存结果（可能不是最新版）"
        return $fallback
    }
    throw "查询 $uri 失败（请求失败或触发限流）；manifest 未改动"
}

function Get-VersionCurlArgs {
    param([string] $Method = 'GET', [string] $Body = '')
    $argsLocal = @('-f', '-H', 'User-Agent: scoop-bucket-update/1.0')
    if ($Method -and $Method -ne 'GET') { $argsLocal += @('-X', $Method) }
    if ($Body) { $argsLocal += @('--data', $Body) }
    return $argsLocal
}

function Get-LatestFromUrl {
    param([string] $Uri, [string] $Regex, [string] $Method = 'GET', [string] $Body = '', [string] $Replace = '')

    # 自定义版本源：抓页面文本，取正则里 (?<version>...) 或第 1 个捕获组
    $validator = {
        param([string[]] $lines)
        $m = [regex]::Match(($lines -join "`n"), $Regex)
        if (!$m.Success) { return $false }
        $g = $m.Groups['version']
        $v = if ($g -and $g.Success) { $g.Value } else { $m.Groups[1].Value }
        return [bool] $v
    }
    $res = Invoke-ResilientFetch -Uri $Uri -CurlArgs (Get-VersionCurlArgs -Method $Method -Body $Body) -Validator $validator
    if (!$res.OK) { throw "抓取版本页失败: $Uri" }

    $text = $res.Lines -join "`n"
    $m = [regex]::Match($text, $Regex)
    if (!$m.Success) { throw "版本页里没有匹配到版本号: $Uri" }

    $group = $m.Groups['version']
    $v = if ($group -and $group.Success) { $group.Value } else { $m.Groups[1].Value }
    # checkver.replace：把捕获组重排成想要的版本格式（例 构建号 2041009 -> 2.41.9）
    if ($Replace) { $v = ([regex]$Regex).Replace($m.Value, $Replace) }
    if (!$v) { throw "正则没有捕获到版本号（需要 version 命名组或第 1 个捕获组）: $Regex" }
    return $v
}

function Get-LatestDownloadUrl {
    param(
        [string] $Uri, [string] $Regex,
        [string] $Method = 'GET', [string] $Body = '', [string] $UrlTemplate = ''
    )

    # 有的版本源给的下载地址带临时 token，或 build 号与版本号无规律可循：
    # 用 url_regex 的命名组取值，再按 url_template 拼成稳定直链（模板里写 $组名）。
    $validator = {
        param([string[]] $lines)
        return [bool]([regex]::Match(($lines -join "`n"), $Regex).Success)
    }
    $res = Invoke-ResilientFetch -Uri $Uri -CurlArgs (Get-VersionCurlArgs -Method $Method -Body $Body) -Validator $validator
    if (!$res.OK) { throw "抓取下载地址失败: $Uri" }

    $m = [regex]::Match(($res.Lines -join "`n"), $Regex)
    if (!$m.Success) { throw "版本页里没有匹配到下载地址: $Uri" }

    if ($UrlTemplate) {
        $groups = @{}
        foreach ($g in $m.Groups) {
            if ($g.Name -match '^\d+$') { continue }
            $groups[$g.Name] = $g.Value
        }
        $u = [regex]::Replace($UrlTemplate, '\$\{(\w+)\}', {
            param($mm)
            $key = $mm.Groups[1].Value
            if ($groups.ContainsKey($key)) { $groups[$key] } else { $mm.Value }
        })
        return $u
    }

    $group = $m.Groups['url']
    $u = if ($group -and $group.Success) { $group.Value } else { $m.Groups[1].Value }
    if (!$u) { throw "url_regex 没有捕获到下载地址（需要 url 命名组或第 1 个捕获组）: $Regex" }
    return $u
}

function Get-LatestFromRedirect {
    param([string] $Uri, [string] $Regex, [string] $Replace = '')

    # 重定向入口（例如官网 /api/download/redirect/win-x64 跳到最新安装包）：
    # 先发 HEAD 拿 Location 逐跳跟随；HEAD 不奏效时 GET 只取前 4 KB，
    # 从响应头（Location / Content-Disposition）或正文里找安装包地址。全程不下载完整文件。
    $current = $Uri
    $curlBase = @('-H', 'User-Agent: scoop-bucket-update/1.0')
    $candidates = [System.Collections.Generic.List[string]]::new()

    for ($hop = 0; $hop -lt 5; $hop++) {
        $next = $null

        $headValidator = {
            param([string[]] $lines)
            return [bool]([regex]::Match(($lines -join "`n"), '(?im)^location:\s*(\S+)').Success)
        }
        $head = Invoke-ResilientFetch -Uri $current -CurlArgs (@('-I') + $curlBase) -Validator $headValidator -TimeoutSec 10
        if ($head.OK) {
            $loc = [regex]::Match(($head.Lines -join "`n"), '(?im)^location:\s*(\S+)')
            if ($loc.Success) { $next = $loc.Groups[1].Value }
        }

        if (!$next) {
            $tmp = [IO.Path]::GetTempFileName()
            try {
                $getValidator = {
                    param([string[]] $lines)
                    $all = $lines -join "`n"
                    if ([regex]::Match($all, '(?im)^location:\s*(\S+)').Success) { return $true }
                    if ([regex]::Match($all, '(?im)^content-disposition:.*?filename\*?=(?:UTF-8'''')?"?([^";\r\n]+)').Success) { return $true }
                    if ([regex]::Match($all, $Regex).Success) { return $true }
                    if (Test-Path -LiteralPath $tmp) {
                        $body = [IO.File]::ReadAllText($tmp)
                        if ($body -and [regex]::Match($body, $Regex).Success) { return $true }
                    }
                    return $false
                }
                $get = Invoke-ResilientFetch -Uri $current -CurlArgs (@('-D', '-', '-r', '0-4095', '-o', $tmp) + $curlBase) -Validator $getValidator -TimeoutSec 10
                if ($get.OK) {
                    $all = $get.Lines -join "`n"
                    $loc = [regex]::Match($all, '(?im)^location:\s*(\S+)')
                    if ($loc.Success) {
                        $next = $loc.Groups[1].Value
                    } else {
                        $cd = [regex]::Match($all, '(?im)^content-disposition:.*?filename\*?=(?:UTF-8'''')?"?([^";\r\n]+)')
                        if ($cd.Success) { [void]$candidates.Add($cd.Groups[1].Value) }
                        if (Test-Path -LiteralPath $tmp) {
                            $body = [IO.File]::ReadAllText($tmp)
                            if ($body) { [void]$candidates.Add($body) }
                        }
                    }
                }
            } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }

        if (!$next) { break }
        $current = [System.Uri]::new([System.Uri]$current, $next).AbsoluteUri
    }

    [void]$candidates.Add($current)
    foreach ($c in $candidates) {
        $m = [regex]::Match($c, $Regex)
        if (!$m.Success) { continue }
        $group = $m.Groups['version']
        $v = if ($group -and $group.Success) { $group.Value } else { $m.Groups[1].Value }
        if ($Replace) { $v = ([regex]$Regex).Replace($m.Value, $Replace) }
        if ($v) { return $v }
    }
    throw "重定向最终地址里没有匹配到版本号: $current"
}

function Update-ManifestFile {
    param(
        [string] $Path,
        [string] $OldVersion,
        [string] $NewVersion,
        [string] $NewDownloadUrl = ''
    )

    $lines = [System.IO.File]::ReadAllLines($Path)
    $out = [System.Collections.Generic.List[string]]::new()
    $urlIdx = 0
    $verIdx = 0
    $extractIdx = 0
    $fixedUrl = $false
    $removedHash = 0

    # 逐行替换时只认真正的下载地址（顶层的 url 与 architecture.*.url）。
    # checkver.url / autoupdate.url 虽然也叫 "url"，但前者是版本页、后者是模板，
    # 里面没有版本号，若一起替换会直接抛错并中止整个 manifest 的更新。
    $j = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json
    $downloadUrls = [System.Collections.Generic.HashSet[string]]::new()
    if ($j.url) { [void]$downloadUrls.Add("$($j.url)") }
    if ($j.architecture) {
        foreach ($arch in $j.architecture.PSObject.Properties) {
            $archUrl = "$($arch.Value.url)"
            if ($archUrl) { [void]$downloadUrls.Add($archUrl) }
        }
    }

    foreach ($line in $lines) {
        if ($line -match '^(\s*)"version"\s*:\s*"([^"]*)"(,?)\s*$') {
            $out.Add($Matches[1] + '"version": "' + $NewVersion + '"' + $Matches[3])
            $verIdx++
        } elseif ($line -match '^(\s*)"url"\s*:\s*"([^"]*)"(,?)\s*$') {
            $oldUrl = $Matches[2]
            # 已经是模板的 url 行（例如含 $version）或版本页地址，原样保留
            if (!$downloadUrls.Contains($oldUrl) -or $oldUrl.Contains('$')) { $out.Add($line); continue }

            # checkver.url_regex 直接给出了完整下载地址：原样写回，不走版本串替换
            if ($NewDownloadUrl) {
                $out.Add($Matches[1] + '"url": "' + $NewDownloadUrl + '"' + $Matches[3])
                $urlIdx++
                continue
            }

            $template = ConvertTo-VersionTemplate -Url $oldUrl -Version $OldVersion
            $newUrl = Expand-VersionTemplate -Template $template -Version $NewVersion

            # url 里找不到版本号：固定下载地址（如官网重定向入口），保留原 url，仅更新 version
            if (!$template.Contains('$version') -and !$template.Contains('$cleanVersion')) {
                $out.Add($line)
                $fixedUrl = $true
                continue
            }

            $out.Add($Matches[1] + '"url": "' + $newUrl + '"' + $Matches[3])
            $urlIdx++
        } elseif ($line -match '^(\s*)"extract_dir"\s*:\s*"([^"]*)"(,?)\s*$') {
            # Inno 包内目录常叫 app-<version>，升级时同步替换里面的版本号
            $oldExtract = $Matches[2]
            if ($oldExtract.Contains($OldVersion)) {
                $template = ConvertTo-VersionTemplate -Url $oldExtract -Version $OldVersion
                $newExtract = Expand-VersionTemplate -Template $template -Version $NewVersion
                $out.Add($Matches[1] + '"extract_dir": "' + $newExtract + '"' + $Matches[3])
                $extractIdx++
            } else {
                $out.Add($line)
            }
        } elseif ($line -match '^(?<i>\s*)"hash"\s*:\s*"[^"]*"(?<c>,?)\s*$') {
            # 彻底删掉 hash 行；若它本是对象最后一个字段，去掉前一行悬空的逗号
            if ($Matches['c'] -ne ',' -and $out.Count -gt 0) {
                $out[$out.Count - 1] = $out[$out.Count - 1] -replace ',\s*$', ''
            }
            $removedHash++
        } else {
            $out.Add($line)
        }
    }

    if ($verIdx -eq 0 -and $urlIdx -eq 0 -and !$fixedUrl) { throw "manifest 里没有可更新的 version/url: $Path" }

    $newLines = $out.ToArray()
    $changed = [string]::Join("`n", $newLines) -ne [string]::Join("`n", $lines)
    if ($changed) {
        # 统一 LF，避免每次写回都把整文件行尾改成 CRLF
        [System.IO.File]::WriteAllText($Path, ([string]::Join("`n", $newLines) + "`n"), [Text.UTF8Encoding]::new($false))
    }
    return [pscustomobject]@{ Changed = $changed; UrlCount = $urlIdx; FixedUrl = $fixedUrl; RemovedHash = $removedHash }
}

# ---------------------------------------------------------------- 主流程

# 软件清单完全来自数据目录
$manifests = @(Get-ChildItem -LiteralPath $BucketDir -Filter '*.json' -File | Sort-Object Name)
if ($manifests.Count -eq 0) { throw "数据目录里没有 manifest: $BucketDir" }
$available = @($manifests.BaseName)

if ($App.Count -gt 0) {
    $targets = $App
} else {
    $targets = $available
}

$updated = [System.Collections.Generic.List[string]]::new()

foreach ($name in $targets) {
    if ($available -notcontains $name) {
        Write-Warning "未知应用: $name（数据目录里有: $($available -join ', ')）"
        continue
    }

    $path = Join-Path $BucketDir "$name.json"
    try {
        $info = Get-ManifestInfo -Path $path
    } catch {
        Write-Warning "$name : $($_.Exception.Message)"
        continue
    }

    $newUrl = ''
    if ($info.Repo) {
        try {
            $release = Get-LatestRelease -Repo $info.Repo
            $latest = "$($release.tag_name)" -replace '^[vV]', ''
        } catch {
            Write-Warning "$name : 查询 releases 失败 - $($_.Exception.Message)"
            continue
        }
        $source = $info.Repo
    } else {
        try {
            if ($info.Redirect) {
                $latest = Get-LatestFromRedirect -Uri $info.VersionUrl -Regex $info.Regex -Replace $info.Replace
            } else {
                $latest = Get-LatestFromUrl -Uri $info.VersionUrl -Regex $info.Regex -Method $info.Method -Body $info.Body -Replace $info.Replace
            }
        } catch {
            Write-Warning "$name : 查询版本页失败 - $($_.Exception.Message)"
            continue
        }
        if ($info.UrlRegex) {
            try {
                $newUrl = Get-LatestDownloadUrl -Uri $info.VersionUrl -Regex $info.UrlRegex -Method $info.Method -Body $info.Body -UrlTemplate $info.UrlTemplate
            } catch {
                Write-Warning "$name : 查询下载地址失败 - $($_.Exception.Message)"
                continue
            }
        }
        $source = $info.VersionUrl
    }

    if ($info.Version -eq $latest -and !$Force) {
        if ($Check) {
            Write-Host "$name : $($info.Version) -> $latest  [$source]" -ForegroundColor Yellow
            continue
        }
        if ($newUrl -and $newUrl -ne $info.CurrentUrl) {
            Write-Host "$name : $($info.Version) 版本未变，但下载地址已更新" -ForegroundColor Yellow
        } else {
            Write-Host "$name : $($info.Version) (已是最新)  [$source]" -ForegroundColor DarkGray
            continue
        }
    }

    # 版本回落保护：版本源滞后或抖动时（例如官方 latest.yml 停在旧版本），
    # 绝不把 manifest 的 version / url 写回更低版本。含 beta 等非标准版本号时
    # [version] 解析失败，此时不拦截，保持原有行为。
    $cmp = $null
    try { $cmp = ([version]$latest).CompareTo([version]$info.Version) } catch { }
    if ($null -ne $cmp -and $cmp -lt 0) {
        Write-Warning "$name : 版本源报告的最新版 $latest 低于当前 $($info.Version)，疑似源滞后，已跳过（manifest 未改动）"
        continue
    }

    if ($Check) {
        Write-Host "$name : $($info.Version) -> $latest  [$source]" -ForegroundColor Yellow
        continue
    }

    # 写回前先确认新直链真的能下：官方常先改版本号、后传包，直接写回会得到 404
    if (!$SkipUrlCheck) {
        $prospective = @(Get-ProspectiveUrls -Path $path -OldVersion $info.Version -NewVersion $latest -NewDownloadUrl $newUrl)
        if ($prospective.Count -gt 0) {
            $missing = @($prospective | Where-Object { !(Test-DownloadUrl -Uri $_) })
            if ($missing.Count -gt 0) {
                Write-Warning "$name : 版本源已到 $latest，但下载地址还不可用，已跳过（manifest 未改动）：$($missing -join ', ')"
                continue
            }
        }
    }

    try {
        $result = Update-ManifestFile -Path $path -OldVersion $info.Version -NewVersion $latest -NewDownloadUrl $newUrl
    } catch {
        Write-Warning "$name : 更新失败 - $($_.Exception.Message)"
        continue
    }

    if ($result.Changed) {
        $extra = if ($result.RemovedHash -gt 0) { "，清除 $($result.RemovedHash) 行旧 hash" } else { '' }
        $urlInfo = if ($result.UrlCount -gt 0) { "已写回 $($result.UrlCount) 组 url" } elseif ($result.FixedUrl) { "url 为固定下载地址，未改动" } else { "无 url 变更" }
        Write-Host "$name : $($info.Version) -> $latest  $urlInfo（零下载、无 hash）$extra" -ForegroundColor Green
        $updated.Add($name)
    } else {
        Write-Host "$name : $latest  内容无变化" -ForegroundColor DarkGray
    }
}

if ($script:ReleaseCacheDirty) {
    if (!(Test-Path -LiteralPath $CacheDir)) { New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null }
    [System.IO.File]::WriteAllText($ReleaseCachePath, ($script:ReleaseCache | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
}

# 脚本只改 manifest，不提交、不推送；由调用方（本地或 CI）自行 git commit + push
if ($updated.Count -gt 0) {
    Write-Host "`nmanifest 已更新：$($updated -join ', ')。请自行提交并推送。" -ForegroundColor Cyan
}

# 避免最后一次 curl 的失败退出码（如 403 -> 22）被当成脚本执行失败
$global:LASTEXITCODE = 0
