<#
.SYNOPSIS
    Federates a table on one SQLFed node: adds its syncGUID column and the SQLFed trigger.

.DESCRIPTION
    Run on every node for each table you federate. The script:
      - checks the table exists, and whether it has an IDENTITY column
      - adds a syncGUID uniqueidentifier column (default NEWID()) if the table doesn't have one
      - creates trg_<table>_sync from templates/trg_TABLENAME_sync.sql, passing 1 to pr_sync_trigger
        when the table has an IDENTITY column (so inserts carry the same identity values everywhere)

    Every node must start with identical data for the table, including identical syncGUID values,
    because SQLFed matches rows across nodes by syncGUID.
    Starting a federation: run this script on FedMaster for each table, then build each new node by
    restoring FedMaster's databases. The restore carries the triggers and syncGUID values, so nothing needs
    to run on the new nodes.
    Adding a table to a running federation:
      1. Run this script on FedMaster (it fills syncGUID for existing rows there).
      2. Copy the table, or the whole database, from FedMaster to each node.
      3. Run this script on each node (it finds syncGUID already present and only adds the trigger).
    Use -AllowNewGuids only for an empty table, or if you understand the consequences.

.EXAMPLE
    .\Add-FederatedTable.ps1 -SqlInstance SQLFED01 -Database Orders -Table orderHeader
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$SqlInstance = 'localhost',
    [pscredential]$SqlCredential,
    [Parameter(Mandatory)][string]$Database,
    [Parameter(Mandatory)][string]$Table,
    [string]$Schema = 'dbo',
    # Allow adding syncGUID to a table that already has rows on a node that isn't FedMaster.
    [switch]$AllowNewGuids
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot

$b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$b['Data Source'] = $SqlInstance; $b['Initial Catalog'] = $Database; $b['Application Name'] = 'SQLFed Add-FederatedTable'
if ($SqlCredential) { $b['User ID'] = $SqlCredential.UserName; $b['Password'] = $SqlCredential.GetNetworkCredential().Password }
else { $b['Integrated Security'] = $true }
$conn = New-Object System.Data.SqlClient.SqlConnection $b.ConnectionString
$conn.Open()
function Q([string]$Sql, [hashtable]$P = @{}) {
    $c = $conn.CreateCommand(); $c.CommandText = $Sql; $c.CommandTimeout = 0
    foreach ($k in $P.Keys) { [void]$c.Parameters.AddWithValue("@$k", $P[$k]) }
    $c.ExecuteScalar()
}
function X([string]$Sql) { $c = $conn.CreateCommand(); $c.CommandText = $Sql; $c.CommandTimeout = 0; [void]$c.ExecuteNonQuery() }

$full = "[$Schema].[$Table]"
if (-not (Q "select object_id(@t, 'U')" @{ t = "$Schema.$Table" })) { throw "Table $Schema.$Table not found in $Database on $SqlInstance." }
if (-not (Q "select db_id('Synchronize')")) { throw "SQLFed isn't installed on $SqlInstance (no Synchronize database). Run Install-SQLFed.ps1 first." }

$identityCol = Q "select name from sys.columns where object_id = object_id(@t) and is_identity = 1" @{ t = "$Schema.$Table" }
$hasGuid = Q "select count(*) from sys.columns where object_id = object_id(@t) and name = 'syncGUID'" @{ t = "$Schema.$Table" }
$rows = Q "select count_big(*) from $full"
$role = Q "select top 1 settingValue from Synchronize.dbo.dm_settings where settingName = 'Federation'"

if ($identityCol -and $identityCol -ne 'ukey') {
    Write-Warning "The IDENTITY column is named '$identityCol'. SQLFed's update statements skip a column named 'ukey'; any other identity column name will make federated updates fail. Rename it to ukey, or remove IDENTITY."
}

if (-not $hasGuid) {
    if ($rows -gt 0 -and $role -ne 'Master' -and -not $AllowNewGuids) {
        throw "$full has $rows rows but no syncGUID column, and this node isn't FedMaster. Add syncGUID on FedMaster first and copy the table to this node, so syncGUID values match. (-AllowNewGuids overrides this.)"
    }
    if ($PSCmdlet.ShouldProcess($full, 'Add syncGUID column')) {
        X "alter table $full add syncGUID uniqueidentifier not null constraint [df_${Table}_syncGUID] default newid() with values"
        X "create index [ix_${Table}_syncGUID] on $full (syncGUID)"
        Write-Host "Added syncGUID to $full ($rows existing rows given new values)."
    }
} else {
    Write-Host "$full already has syncGUID."
}

$template = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\trg_TABLENAME_sync.sql'))
$create = $template.Substring($template.IndexOf('create trigger', [StringComparison]::OrdinalIgnoreCase))
$create = $create -replace 'TABLENAME', $Table -replace '\[dbo\]', "[$Schema]"
$create = $create -replace "pr_sync_trigger @cDatabaseName, '$Table', 1", "pr_sync_trigger @cDatabaseName, '$Table', $([int][bool]$identityCol)"
if ($PSCmdlet.ShouldProcess($full, "Create trg_${Table}_sync")) {
    X "if object_id('[$Schema].[trg_${Table}_sync]', 'TR') is not null drop trigger [$Schema].[trg_${Table}_sync]"
    X $create
    Write-Host "Created trigger trg_${Table}_sync on $full (IDENTITY_INSERT: $([bool]$identityCol))."
}
$conn.Close()
