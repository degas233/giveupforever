$ErrorActionPreference = "Stop"
$Port = 4173
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

function Send-Response($Context, [int]$Status, [string]$ContentType, [string]$Body) {
  $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
  $Context.Response.StatusCode = $Status
  $Context.Response.ContentType = $ContentType
  $Context.Response.ContentLength64 = $bytes.Length
  $Context.Response.Headers["X-Content-Type-Options"] = "nosniff"
  $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
  $Context.Response.Close()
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

    if ($path -eq "/images.json") {
      try {
        $json = [IO.File]::ReadAllText((Join-Path $Root "images.json"), [Text.Encoding]::UTF8)
        Send-Response $context 200 "application/json; charset=utf-8" $json
      } catch {
        Send-Response $context 500 "text/plain; charset=utf-8" "Could not read images.json: $($_.Exception.Message)"
      }
      continue
    }

    Send-Response $context 404 "text/plain; charset=utf-8" "Not Found"
  }
} finally {
  $listener.Stop()
  $listener.Close()
}
