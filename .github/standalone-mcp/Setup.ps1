param([string] $EditorPath = (Join-Path $env:ProgramFiles 'Ludork\Ludork.exe'))

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$project = Get-Item -LiteralPath (Join-Path $root 'Main.proj')
$editor = Get-Item -LiteralPath $EditorPath
if ($editor.PSIsContainer -or $editor.Name -ine 'Ludork.exe') {
    throw 'Specify the installed Ludork.exe with -EditorPath.'
}

# Both templates use double-quoted strings. Substitute each original token once.
$paths = @{
    'EDITOR' = ConvertTo-Json -InputObject $editor.FullName -Compress
    'PROJECT' = ConvertTo-Json -InputObject $project.FullName -Compress
}
$templates = [ordered]@{
    '.codex/config.toml' = 'CodexConfig.toml.template'
    '.mcp.json' = 'ClaudeMcp.json.template'
}
foreach ($file in $templates.Keys) {
    $target = Join-Path $root $file
    if (Test-Path -LiteralPath $target) {
        Write-Warning "Keeping existing $target. See MCP/README.md to merge the Ludork settings."
        continue
    }
    $template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $templates[$file]))
    $content = [regex]::Replace($template, '"@LUDORK_(EDITOR|PROJECT)@"', {
        param($match)
        $paths[$match.Groups[1].Value]
    })
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
    $stream = [IO.File]::Open($target, [IO.FileMode]::CreateNew)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($content)
        $stream.Write($bytes, 0, $bytes.Length)
    } finally {
        $stream.Dispose()
    }
    Write-Host "Created $target"
}
