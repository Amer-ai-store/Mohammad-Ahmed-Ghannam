# Store catalog extraction. Reads the source; saves the snapshot on this machine.
param(
    [Parameter(Mandatory)] [string]$Workspace,
    [Parameter(Mandatory)] [string]$CredentialFile,
    [Parameter(Mandatory)] [string]$SqlUser
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$connection = $null
$credential = $null
$pendingPath = $null

function Read-CatalogTables($Db) {
    $query = $Db.CreateCommand()
    $query.CommandTimeout = 12
    $query.CommandText = @'
SET LOCK_TIMEOUT 1200;
SET DEADLOCK_PRIORITY LOW;

SELECT FamCode,FamDesc,Level,IsVat,VatPer
FROM dbo.Families WHERE Code1='01' AND Code2='04' ORDER BY FamCode;

SELECT i.ItemcodeSeq,i.ItemCode,i.FamCode,i.Description,i.DescriptionE,i.FullDesc,
  i.Active,i.notActive,i.IsScale,i.ISScaleItem,i.IsTax,i.Tax,i.BuyUnit,i.PackUnit,
  i.POS_Item,i.FreeItem,i.ItemSpecialTax,i.ItemSpecialTaxPer,i.SpecialTaxPer,i.ServiceCharge
FROM dbo.Items i JOIN dbo.Families f ON f.FamCode=i.FamCode
WHERE f.Code1='01' AND f.Code2='04' ORDER BY i.ItemcodeSeq;

SELECT u.ItemCodeSeq,u.Unit1Code,u.UnitID,m.Description AS UnitDescription,
  m.SmalestUnit,m.uPercentage,u.BranchNo,u.PID,u.PriceVal,u.PriceValToCalcTax
FROM dbo.UnitCode u JOIN dbo.Items i ON i.ItemcodeSeq=u.ItemCodeSeq
JOIN dbo.Families f ON f.FamCode=i.FamCode LEFT JOIN dbo.Units m ON m.UnitID=u.UnitID
WHERE f.Code1='01' AND f.Code2='04'
ORDER BY u.ItemCodeSeq,u.Unit1Code,u.BranchNo,u.PID,u.PriceVal;

SELECT h.ItemcodeSeq,h.Barcode,h.HotKey,h.ScaleNo
FROM dbo.Barcode_Scale_HotKey h JOIN dbo.Items i ON i.ItemcodeSeq=h.ItemcodeSeq
JOIN dbo.Families f ON f.FamCode=i.FamCode
WHERE f.Code1='01' AND f.Code2='04' ORDER BY h.ScaleNo,h.HotKey,h.ItemcodeSeq,h.Barcode;

SELECT No,Master_Template_No,Branch_No,Level_Count,Hot_Key_Count
FROM dbo.Scale_Setting WHERE No IN (2,6) ORDER BY No;

SELECT Id,Master_Template_No,PluCode,Order_No
FROM dbo.Scale_TemplateDetailes WHERE Master_Template_No IN (3,6)
ORDER BY Master_Template_No,Order_No,Id;
'@
    $reader = $query.ExecuteReader()
    $pages = [Collections.Generic.List[object]]::new()
    try {
        do {
            $rows = [Collections.Generic.List[object]]::new()
            while ($reader.Read()) {
                $row = [ordered]@{}
                for ($i = 0; $i -lt $reader.FieldCount; $i++) {
                    $row[$reader.GetName($i)] = if ($reader.IsDBNull($i)) { $null } else { $reader.GetValue($i) }
                }
                $rows.Add([pscustomobject]$row)
            }
            $pages.Add($rows.ToArray())
        } while ($reader.NextResult())
    } finally {
        $reader.Dispose()
        $query.Dispose()
    }
    return ,$pages.ToArray()
}

function TextCode($Value) {
    if ($null -eq $Value) { throw 'SOURCE_CODE_EMPTY' }
    $code = ([string]$Value).Trim()
    if ($code.Length -eq 0 -or $code.Length -gt 80 -or $code -match '[\x00-\x1f\x7f]') {
        throw 'SOURCE_CODE_INVALID'
    }
    return $code
}

function Add-Key($Kind, $Profile, $Code, $Unit, $Index) {
    $identity = "$Kind|${Profile}|$Code"
    if ($Index.ContainsKey($identity)) {
        $current = $Index[$identity]
        if ($current.itemCode -ne $Unit.itemCode -or $current.unitCode -ne $Unit.unitCode) {
            throw 'SOURCE_SCALE_OR_BARCODE_CONFLICT'
        }
        return
    }
    $Index[$identity] = [ordered]@{
        kind=$Kind; profile=$Profile; code=$Code
        itemCode=$Unit.itemCode; unitCode=$Unit.unitCode
    }
}

try {
    $secretPath = $CredentialFile
    $lines = @(Get-Content -LiteralPath $secretPath | Where-Object {
        $_ -match '^\s*(?:SQLCMDPASSWORD|JAWAFA_SQL_PASSWORD|MSSQL_SA_PASSWORD|SQL_SA_PASSWORD|SQL_PASSWORD|SA_PASSWORD|DB_PASSWORD)\s*='
    })
    if ($lines.Count -ne 1) { throw 'SQL_SECRET_KEY_UNRECOGNIZED' }
    $password = ($lines[0] -split '=',2)[1].Trim()
    if (($password.StartsWith('"') -and $password.EndsWith('"')) -or
        ($password.StartsWith("'") -and $password.EndsWith("'"))) {
        $password = $password.Substring(1,$password.Length-2)
    }
    if (-not $password) { throw 'SQL_SECRET_EMPTY' }
    $credential = ConvertTo-SecureString -String $password -AsPlainText -Force
    $credential.MakeReadOnly()
    $password = $null
    $lines = $null
    $connection = [Data.SqlClient.SqlConnection]::new(
        'Data Source=lpc:.;Initial Catalog=Jawafa_DB;Connect Timeout=5;Application Name=JawafaProduceCatalogExport'
    )
    $connection.Credential = [Data.SqlClient.SqlCredential]::new($SqlUser,$credential)
    $connection.Open()
    if ($connection.Database -ne 'Jawafa_DB') { throw 'UNEXPECTED_DATABASE' }

    # Snapshot isolation is off on this host. Two complete bounded reads must match.
    $first = Read-CatalogTables $connection
    $second = Read-CatalogTables $connection
    $readCompleted = [DateTime]::UtcNow
    $connection.Close()
    if ((ConvertTo-Json -InputObject $first -Compress -Depth 9) -cne
        (ConvertTo-Json -InputObject $second -Compress -Depth 9)) {
        throw 'CATALOG_CHANGED_DURING_READ'
    }
    if ($first.Count -ne 6) { throw 'SOURCE_RESULT_SETS_MISSING' }
    $families, $items, $sourceUnits, $hotkeys, $settings, $templateRows = $first
    if (($families.FamCode -join ',') -ne '0104,010401,010402' -or $items.Count -eq 0 -or $sourceUnits.Count -eq 0) {
        throw 'FAMILY_SCOPE_CHANGED'
    }
    $leaf = @($families | Where-Object FamCode -eq '010401')[0]
    if ($leaf.VatPer -ne 0) { throw 'FAMILY_TAX_MAPPING_CHANGED' }
    $bySeq = @{}
    $itemCodes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $normalizedItems = [Collections.Generic.List[object]]::new()
    foreach ($item in $items) {
        if ($item.FamCode -ne '010401') { throw 'FAMILY_NEEDS_A_SEPARATE_IMPORT_BATCH' }
        if ($null -eq $item.Tax -or $item.Tax -ne 0 -or $item.ItemSpecialTax -or
            $item.ItemSpecialTaxPer -or $item.SpecialTaxPer -or $item.ServiceCharge) {
            throw 'ITEM_TAX_MAPPING_CHANGED'
        }
        $code = TextCode $item.ItemCode
        $name = ([string]$item.Description).Trim()
        if ($name.Length -eq 0 -or $name.Length -gt 240 -or $name -match '[\x00-\x1f\x7f]') {
            throw 'ITEM_DESCRIPTION_INVALID'
        }
        if (-not $itemCodes.Add($code) -or $bySeq.ContainsKey([int]$item.ItemcodeSeq)) {
            throw 'DUPLICATE_SOURCE_ITEM'
        }
        $entry = [ordered]@{
            itemCode=$code; familyCode=[string]$item.FamCode; description=$name
            active=($item.Active -eq $true -and $item.notActive -eq $false)
            sourceData=[ordered]@{
                itemSeq=$item.ItemcodeSeq; descriptionEn=$item.DescriptionE; fullDescription=$item.FullDesc
                active=$item.Active; notActive=$item.notActive; isScale=$item.IsScale; isScaleItem=$item.ISScaleItem
                isTax=$item.IsTax; tax=$item.Tax; buyUnit=$item.BuyUnit; packUnit=$item.PackUnit
                posItem=$item.POS_Item; freeItem=$item.FreeItem
                sourceUnits=[Collections.Generic.List[object]]::new()
            }
        }
        $bySeq[[int]$item.ItemcodeSeq] = $entry
        $normalizedItems.Add($entry)
    }

    $units = [Collections.Generic.List[object]]::new()
    $byBarcode = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $byNumericBar = @{}
    $ambiguousNumeric = [Collections.Generic.HashSet[int]]::new()
    $keys = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($group in ($sourceUnits | Group-Object -Property { TextCode $_.Unit1Code } -CaseSensitive | Sort-Object Name)) {
        $record = $group.Group[0]
        $barcode = TextCode $record.Unit1Code
        $item = $bySeq[[int]$record.ItemCodeSeq]
        if (-not $item -or $record.SmalestUnit -ne $true -or $record.uPercentage -ne 1 -or
            @($group.Group | Where-Object { $_.ItemCodeSeq -ne $record.ItemCodeSeq -or $_.UnitID -ne $record.UnitID }).Count) {
            throw 'UNIT_LINK_OR_CONVERSION_CHANGED'
        }
        $sale = @($group.Group | Where-Object { $_.BranchNo -eq 1 -and $_.PID -eq 1 })
        if ($sale.Count -ne 1 -or $null -eq $sale[0].PriceVal -or $sale[0].PriceVal -le 0) {
            throw 'DEFAULT_PRICE_UNVERIFIED'
        }
        $fils = [decimal]$sale[0].PriceVal * 1000
        if ($fils -ne [decimal]::Truncate($fils) -or $fils -gt 999999999999999) {
            throw 'SOURCE_PRICE_PRECISION_CHANGED'
        }
        $unit = [ordered]@{
            itemCode=$item.itemCode; unitCode=$barcode; baseMilliunitsPerUnit='1000'
            priceFils=$fils.ToString('0',[Globalization.CultureInfo]::InvariantCulture)
            taxBps=0; taxIncluded=$false
        }
        $units.Add($unit)
        $item.sourceData.sourceUnits.Add([ordered]@{
            unitCode=$barcode; unitId=$record.UnitID; unitDescription=$record.UnitDescription
            priceRows=@($group.Group | Select-Object BranchNo,PID,PriceVal,PriceValToCalcTax)
        })
        $byBarcode.Add($barcode,$unit)
        Add-Key 'barcode' '' $barcode $unit $keys
        if ($barcode -cmatch '^[0-9]{1,9}$') {
            $n = [int]$barcode
            if ($byNumericBar.ContainsKey($n)) { [void]$ambiguousNumeric.Add($n) }
            else { $byNumericBar[$n] = $unit }
        }
    }
    if (@($normalizedItems | Where-Object { $_.sourceData.sourceUnits.Count -eq 0 }).Count) {
        throw 'ITEMS_MISSING_UNITS'
    }

    foreach ($key in $hotkeys) {
        $code = TextCode $key.Barcode
        if ($key.HotKey -le 0 -or $key.ScaleNo -le 0 -or -not $byBarcode.ContainsKey($code) -or
            $byBarcode[$code].itemCode -cne $bySeq[[int]$key.ItemcodeSeq].itemCode) {
            throw 'EXPLICIT_SCALE_KEY_UNVERIFIED'
        }
        Add-Key 'hotkey' ('legacy-scale-' + $key.ScaleNo) ([string]$key.HotKey) $byBarcode[$code] $keys
    }

    $layoutCounts = [ordered]@{}
    foreach ($setting in $settings) {
        $profile = 'legacy-scale-setting-' + $setting.No
        if ($setting.Branch_No -ne 1 -or $setting.Level_Count -le 0 -or $setting.Hot_Key_Count -le 0) {
            throw 'SCALE_SETTING_CHANGED'
        }
        $matched = 0
        foreach ($row in ($templateRows | Where-Object Master_Template_No -eq $setting.Master_Template_No)) {
            if ($null -eq $row.PluCode -or $row.PluCode -le 0 -or -not $byNumericBar.ContainsKey([int]$row.PluCode)) { continue }
            if ($ambiguousNumeric.Contains([int]$row.PluCode) -or $row.Order_No -le 0 -or
                $row.Order_No -gt $setting.Level_Count * $setting.Hot_Key_Count) {
                throw 'AMBIGUOUS_TEMPLATE_KEY'
            }
            $unit = $byNumericBar[[int]$row.PluCode]
            Add-Key 'plu' $profile ([string]$row.PluCode) $unit $keys
            Add-Key 'hotkey' $profile ([string]$row.Order_No) $unit $keys
            $matched++
        }
        $layoutCounts[$profile] = $matched
    }
    $keyRows = @($keys.Values | Sort-Object kind,profile,code)
    $counts = [ordered]@{items=$normalizedItems.Count;units=$units.Count;keys=$keyRows.Count}
    $familyCounts = @($families | ForEach-Object {
        $family = $_
        [ordered]@{
            code=$family.FamCode; description=$family.FamDesc
            count=@($items | Where-Object FamCode -eq $family.FamCode).Count
        }
    })
    $snapshot = [ordered]@{
        format=1; source='Jawafa_DB'; complete=$true; familyCode='010401'
        sourceAt=$readCompleted.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        sourceScope=[ordered]@{
            rootFamilyCode='0104'; families=$familyCounts; sqlRead='two-identical-bounded-reads'
            pricingBranch=1; priceList=1; taxRule='verified-zero'
            explicitHotkeyRows=$hotkeys.Count; layoutPositions=$layoutCounts
        }
        counts=$counts; items=$normalizedItems.ToArray(); units=$units.ToArray(); keys=$keyRows
    }

    $path = Join-Path $Workspace ('JawafaProduceCatalog-' + $readCompleted.ToString('yyyyMMddTHHmmssfffZ') + '.json')
    $pendingPath = $path + '.tmp'
    $utf8 = [Text.UTF8Encoding]::new($false)
    $bytes = $utf8.GetBytes((ConvertTo-Json -InputObject $snapshot -Depth 16 -Compress))
    $stream = [IO.File]::Open($pendingPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
    [IO.File]::Move($pendingPath,$path)
    $pendingPath = $null
    [ordered]@{
        staged=$true; file=[IO.Path]::GetFileName($path); sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        sourceAt=$snapshot.sourceAt; scope=$snapshot.sourceScope; counts=$counts
        activeItems=@($normalizedItems | Where-Object { $_.active }).Count; sourcePriceRows=$sourceUnits.Count
        pluKeys=@($keyRows | Where-Object { $_.kind -eq 'plu' }).Count
        hotkeys=@($keyRows | Where-Object { $_.kind -eq 'hotkey' }).Count
    } | ConvertTo-Json -Depth 8 -Compress
} catch {
    $base = $_.Exception.GetBaseException()
    $safe = if ($base.Message -match '^[A-Z_]+$') { $base.Message } else { $base.GetType().Name }
    [ordered]@{staged=$false;error=$safe;sqlNumber=$base.Number;line=$_.InvocationInfo.ScriptLineNumber} | ConvertTo-Json -Compress
    exit 1
} finally {
    if ($connection) { $connection.Dispose() }
    if ($credential) { $credential.Dispose() }
    if ($pendingPath -and (Test-Path -LiteralPath $pendingPath)) { Remove-Item -LiteralPath $pendingPath -Force }
}
