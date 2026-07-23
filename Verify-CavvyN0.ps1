# CavvyN0 EOL IR 审阅与基线管理
param(
    [string]$N0Dir = "E:\spj\CavvyN\example",
    [string]$RefDir = "E:\spj\CavvyN\Reference\cavvy\examples",
    [string]$DiffDir = "E:\spj\CavvyN\diffs",   # diff 报告输出目录
    [switch]$UpdateBaseline,                      # 接受 N0 为新的参考基线
    [switch]$NormalizeOnly                        # 只输出规范化后的 IR 供人工检查
)

$pass = 0; $fail = 0; $missing = 0

function Normalize-IR([string]$raw) {
    $lines = $raw -replace "`r`n", "`n" -replace "`r", "`n" -split "`n"
    $strDefs = [ordered]@{}
    $strKey  = @{}
    $other   = @()

    foreach ($line in $lines) {
        if ($line -match 'source_filename\s*=.*') {
            $other += 'source_filename = "normalized"'
            continue
        }
        if ($line -match '^(@\.str\.(\d+))\s*=.*constant\s+\[.*?\]\s+c"((?:\\.|[^"\\])*)"\00?"\s*,.*$') {
            $oldNum = [int]$matches[2]
            $content = $matches[3]
            $strDefs[$oldNum] = $line
            $strKey[$oldNum] = "$content`t$line"
        } else {
            $other += $line
        }
    }

    $sorted = $strDefs.Keys | Sort-Object { $strKey[$_] }
    $map = @{}
    $newDefs = @()
    $idx = 0
    foreach ($old in $sorted) {
        $map[$old] = $idx
        $line = $strDefs[$old] -replace "@\.str\.$old\b", "@.str.$idx"
        $newDefs += $line
        $idx++
    }

    $newOther = @()
    foreach ($line in $other) {
        $desc = $map.Keys | Sort-Object -Descending
        foreach ($old in $desc) {
            $line = $line -replace "@\.str\.$old\b", "@.str.$($map[$old])"
        }
        $newOther += $line
    }

    return ($newDefs + $newOther) -join "`n"
}

function Get-DiffStats($n0Lines, $refLines) {
    $stats = @{
        strContent = 0      # 字符串常量内容不同（如 "Hello, EOL!" vs "Hello, CavvyN0!"）
        funcName   = 0      # 函数名差异（如 @Main.main vs @hello.main）
        fmtString  = 0      # 格式字符串差异（如 %s vs %ld）
        other      = 0
    }

    $max = [Math]::Max($n0Lines.Count, $refLines.Count)
    for ($i = 0; $i -lt $max; $i++) {
        $a = if ($i -lt $n0Lines.Count) { $n0Lines[$i] } else { "" }
        $b = if ($i -lt $refLines.Count) { $l2Lines[$i] } else { "" }
        if ($a -eq $b) { continue }

        if ($a -match 'c"([^"]*)"' -and $b -match 'c"([^"]*)"') {
            if ($matches[1] -ne $matches[2]) { $stats.strContent++ }
        }
        elseif ($a -match 'define\s+\w+\s+@(\w+)' -and $b -match 'define\s+\w+\s+@(\w+)') {
            if ($matches[1] -ne $matches[2]) { $stats.funcName++ }
        }
        elseif ($a -match '%(s|ld|d|f)' -or $b -match '%(s|ld|d|f)') {
            $stats.fmtString++
        } else {
            $stats.other++
        }
    }
    return $stats
}

# 确保 diff 目录存在
if (-not (Test-Path $DiffDir)) { New-Item -ItemType Directory -Path $DiffDir | Out-Null }

Write-Host "=== CavvyN0 EOL IR 审阅 ===" -ForegroundColor Cyan
Write-Host "N0 目录 : $N0Dir"
Write-Host "参考目录: $RefDir"
Write-Host "Diff目录: $DiffDir"
if ($UpdateBaseline) { Write-Host "模式    : 更新基线 (N0 -> Ref)" -ForegroundColor Magenta }
else { Write-Host "模式    : 审阅差异" }
Write-Host ""

Get-ChildItem -Path $N0Dir -Filter "*.eol.ll" | Sort-Object Name | ForEach-Object {
    $n0Name = $_.Name
    $refName = $n0Name -replace '\.eol\.ll$', '.ll'
    $refPath = Join-Path $RefDir $refName
    $n0Path = $_.FullName

    if (-not (Test-Path $refPath)) {
        Write-Host "[MISS] $n0Name -> 参考目录缺少 $refName" -ForegroundColor Yellow
        $missing++
        return
    }

    $n0Raw = [System.IO.File]::ReadAllText($n0Path)
    $refRaw = [System.IO.File]::ReadAllText($refPath)
    $n0Norm = Normalize-IR $n0Raw
    $refNorm = Normalize-IR $refRaw

    if ($NormalizeOnly) {
        $n0Norm | Set-Content (Join-Path $DiffDir "$n0Name.norm.ll") -Encoding UTF8
        $refNorm | Set-Content (Join-Path $DiffDir "$refName.norm.ll") -Encoding UTF8
        Write-Host "[NORM] $n0Name / $refName -> $DiffDir"
        return
    }

    if ($n0Norm -eq $refNorm) {
        Write-Host "[PASS] $n0Name" -ForegroundColor Green
        $pass++
    } else {
        Write-Host "[DIFF] $n0Name" -ForegroundColor Yellow
        $fail++

        # 生成统一 diff 报告
        $n0Lines = $n0Norm -split "`n"
        $refLines = $refNorm -split "`n"
        $report = @()
        $report += "=== $n0Name vs $refName ==="
        $report += "N0: $n0Path"
        $report += "Ref: $refPath"
        $report += ""

        $max = [Math]::Max($n0Lines.Count, $refLines.Count)
        for ($i = 0; $i -lt $max; $i++) {
            $a = if ($i -lt $n0Lines.Count) { $n0Lines[$i] } else { "<EOF>" }
            $b = if ($i -lt $refLines.Count) { $refLines[$i] } else { "<EOF>" }
            if ($a -ne $b) {
                $report += "@@ Line $($i+1) @@"
                $report += "- $b"   # 参考（旧）
                $report += "+ $a"   # N0（新）
                $report += ""
            }
        }

        $reportPath = Join-Path $DiffDir "$n0Name.diff.txt"
        $report | Set-Content $reportPath -Encoding UTF8
        Write-Host "       -> 报告: $reportPath" -ForegroundColor DarkGray

        if ($UpdateBaseline) {
            # 用 N0 的规范化版本更新参考基线（保留原始文件名 .ll）
            $n0Raw | Set-Content $refPath -Encoding UTF8
            Write-Host "       -> 基线已更新" -ForegroundColor Green
        }
    }
}

# 反向缺失检查
Get-ChildItem -Path $RefDir -Filter "*.ll" | Sort-Object Name | ForEach-Object {
    $expected = $_.Name -replace '\.ll$', '.eol.ll'
    if (-not (Test-Path (Join-Path $N0Dir $expected))) {
        Write-Host "[MISS] 参考 $($_.Name) 在 N0 无对应" -ForegroundColor Yellow
        $missing++
    }
}

Write-Host ""
Write-Host "=== 统计 ===" -ForegroundColor Cyan
Write-Host "通过 : $pass" -ForegroundColor Green
Write-Host "差异 : $fail" -ForegroundColor Yellow
Write-Host "缺失 : $missing" -ForegroundColor Yellow

if ($UpdateBaseline) {
    Write-Host "`n基线更新完成。Reference 目录已同步为 N0 输出。" -ForegroundColor Green
} elseif ($fail -gt 0) {
    Write-Host "`n发现 $fail 处差异，diff 报告已保存到 $DiffDir" -ForegroundColor Yellow
    Write-Host "确认是 Bugfix 后，运行："
    Write-Host "  .\Verify-CavvyN0.ps1 -UpdateBaseline" -ForegroundColor Cyan
}