param([string]$OutputPath)
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Port = 4173
$PageSize = 30
$Creators = @(
  @{ mid = "297234704" },
  @{ mid = "545450012" },
  @{ mid = "544525287" },
  @{ mid = "1607980492" }
)
$MixinKeyOrder = @(
  46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
  27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
  37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
  22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
)
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$CachedResults = $null
$CacheExpiresAt = [DateTime]::MinValue

function Get-ImageKey([string]$Url) {
  $filename = [IO.Path]::GetFileName(([Uri]$Url).AbsolutePath)
  return [IO.Path]::GetFileNameWithoutExtension($filename)
}

function Get-Md5([string]$Value) {
  $md5 = [Security.Cryptography.MD5]::Create()
  try {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Value)
    return ([BitConverter]::ToString($md5.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
  } finally {
    $md5.Dispose()
  }
}

function Get-BilibiliVideos([string]$MidValue, [string]$ImageKey, [string]$SubKey) {
  $headers = @{
    "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36"
    "Referer" = "https://www.bilibili.com/"
  }
  $source = $ImageKey + $SubKey
  $mixinKey = -join ($MixinKeyOrder | ForEach-Object { $source[$_] })
  $mixinKey = $mixinKey.Substring(0, 32)
  $videos = New-Object "System.Collections.Generic.List[object]"
  $pageNumber = 1
  $totalPages = $null

  while ($null -eq $totalPages -or $pageNumber -le $totalPages) {
    $wts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $parameters = @(
      @{ Key = "mid"; Value = $MidValue },
      @{ Key = "ps"; Value = "$PageSize" },
      @{ Key = "pn"; Value = "$pageNumber" },
      @{ Key = "order"; Value = "pubdate" },
      @{ Key = "tid"; Value = "0" },
      @{ Key = "keyword"; Value = "" },
      @{ Key = "platform"; Value = "web" },
      @{ Key = "web_location"; Value = "1550101" },
      @{ Key = "order_avoided"; Value = "true" },
      @{ Key = "wts"; Value = "$wts" }
    )
    $query = (($parameters | Sort-Object Key | ForEach-Object {
      "$($_.Key)=$([Uri]::EscapeDataString($_.Value))"
    }) -join "&")
    $signature = Get-Md5 ($query + $mixinKey)
    $signedUrl = "https://api.bilibili.com/x/space/wbi/arc/search?$query&w_rid=$signature"

    try {
      $result = Invoke-RestMethod -Uri $signedUrl -Headers $headers -TimeoutSec 15
      if ($result.code -ne 0) {
        throw "Bilibili API error ($($result.code)): $($result.message)"
      }
    } catch {
      if ($videos.Count -gt 0) {
        return [PSCustomObject]@{
          videos = @($videos.ToArray())
          error = "Could not fetch page ${pageNumber}: $($_.Exception.Message)"
        }
      }
      throw
    }

    if ($null -eq $result.data.list.vlist) {
      if ($pageNumber -eq 1) { throw "Bilibili returned an invalid video list" }
      break
    }

    foreach ($item in $result.data.list.vlist) {
      $cover = [string]$item.pic
      if ($cover.StartsWith("//")) { $cover = "https:$cover" }
      if ($item.bvid -match "^BV[\w]+$" -and $cover -match "^https://") {
        $videos.Add([PSCustomObject]@{
          bvid = [string]$item.bvid
          title = [string]$item.title
          cover = $cover
          created = [long]$item.created
          play = [long]$item.play
        })
      }
    }

    if ($null -eq $totalPages) {
      $totalCount = [long]$result.data.page.count
      $totalPages = [int][Math]::Ceiling($totalCount / [double]$PageSize)
      if ($totalPages -lt 1) { break }
    }
    if ($pageNumber -ge $totalPages) { break }
    $pageNumber++
    Start-Sleep -Milliseconds 400
  }

  return [PSCustomObject]@{
    videos = @($videos.ToArray())
    error = $null
  }
}

function Get-CreatorResults {
  $headers = @{
    "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36"
    "Referer" = "https://www.bilibili.com/"
  }
  $nav = Invoke-RestMethod -Uri "https://api.bilibili.com/x/web-interface/nav" -Headers $headers -TimeoutSec 15
  if (-not $nav.data.wbi_img.img_url -or -not $nav.data.wbi_img.sub_url) {
    throw "Could not retrieve Bilibili signing keys"
  }

  $imageKey = Get-ImageKey $nav.data.wbi_img.img_url
  $subKey = Get-ImageKey $nav.data.wbi_img.sub_url
  $results = @()
  foreach ($creator in $Creators) {
    try {
      $fetchResult = Get-BilibiliVideos $creator.mid $imageKey $subKey
      $results += [PSCustomObject]@{
        mid = $creator.mid
        videos = @($fetchResult.videos)
        error = $fetchResult.error
      }
    } catch {
      $results += [PSCustomObject]@{
        mid = $creator.mid
        videos = @()
        error = "Sync failed: $($_.Exception.Message)"
      }
    }
    Start-Sleep -Milliseconds 1200
  }
  return ,$results
}

function Send-Response($Context, [int]$Status, [string]$ContentType, [string]$Body) {
  $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
  $Context.Response.StatusCode = $Status
  $Context.Response.ContentType = $ContentType
  $Context.Response.ContentLength64 = $bytes.Length
  $Context.Response.Headers["X-Content-Type-Options"] = "nosniff"
  $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
  $Context.Response.Close()
}

if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
  try {
    $results = Get-CreatorResults
  } catch {
    $results = @($Creators | ForEach-Object {
      [PSCustomObject]@{
        mid = $_.mid
        videos = @()
        error = "Sync failed: $($_.Exception.Message)"
      }
    })
  }
  $json = @{ creators = @($results) } | ConvertTo-Json -Depth 6 -Compress
  $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
  [IO.File]::WriteAllText([IO.Path]::GetFullPath($OutputPath), $json, $encoding)
  Write-Output "Updated $OutputPath for $($results.Count) creators."
  exit 0
}

$listener = New-Object Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()
Write-Host "Portfolio is running at http://127.0.0.1:$Port"
Write-Host "Press Ctrl+C to stop the server."

try {
  while ($listener.IsListening) {
    $context = $listener.GetContext()
    $request = $context.Request
    $path = $request.Url.AbsolutePath

    if ($request.HttpMethod -ne "GET") {
      Send-Response $context 405 "text/plain; charset=utf-8" "Method Not Allowed"
      continue
    }

    if ($path -eq "/") {
      try {
        $html = [IO.File]::ReadAllText((Join-Path $Root "index.html"), [Text.Encoding]::UTF8)
        Send-Response $context 200 "text/html; charset=utf-8" $html
      } catch {
        Send-Response $context 500 "text/plain; charset=utf-8" "Could not read index.html: $($_.Exception.Message)"
      }
      continue
    }

    if ($path -eq "/api/videos" -or $path -eq "/videos.json") {
      try {
        if ($null -eq $CachedResults -or [DateTime]::UtcNow -ge $CacheExpiresAt) {
          $CachedResults = Get-CreatorResults
          $CacheExpiresAt = [DateTime]::UtcNow.AddSeconds(90)
        }
        $json = @{ creators = @($CachedResults) } | ConvertTo-Json -Depth 6 -Compress
        Send-Response $context 200 "application/json; charset=utf-8" $json
      } catch {
        $json = @{ error = "Could not sync Bilibili posts: $($_.Exception.Message)" } | ConvertTo-Json -Compress
        Send-Response $context 502 "application/json; charset=utf-8" $json
      }
      continue
    }

    Send-Response $context 404 "text/plain; charset=utf-8" "Not Found"
  }
} finally {
  $listener.Stop()
  $listener.Close()
}
