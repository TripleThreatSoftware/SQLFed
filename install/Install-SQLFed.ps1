<#
.SYNOPSIS
    Installs SQLFed (the Synchronize database and its jobs) on one SQL Server node.

.DESCRIPTION
    Run once per node, FedMaster included, from a copy of the SQLFed repository. The script:
      1. Checks the instance (edition, SQL Agent, an existing Synchronize database)
      2. Enables the server options SQLFed uses (xp_cmdshell for bulk transfers, remote access)
      3. Creates the Synchronize database and its tables, functions, procedures and triggers
      4. Creates the FEDERATIONMASTER.PRO and FEDERATIONMASTER2.PRO linked servers
      5. Writes this node's settings (role, FedMaster name, alert addresses, slow pipe, thresholds)
      6. Optionally points pr_sendEmail at Database Mail and fn_returnSynchronizedNodes at your node list
      7. Creates the Synchronize and trim jobs (the Synchronize job is created disabled unless -EnableJob)

    Then federate tables with Add-FederatedTable.ps1.

    Supports SQL Server 2005 and later. Two ways to run SQLFed's jobs:
      SQL Server Web, Standard or Enterprise edition: SQL Server Agent (-JobAgent SqlAgent, the default)
      SQL Server Express: SQL Free Agent (https://www.sqlfreeagent.com). Install SQL Free Agent first,
        then run this script with -JobAgent FreeAgent. Jobs are created with the standard msdb
        procedures, which SQL Free Agent runs.

.EXAMPLE
    # FedMaster
    .\Install-SQLFed.ps1 -SqlInstance SQLFED01 -Role FedMaster -FedMaster SQLFED01 -FedMasterSecondary SQLFED02 `
        -AlertFrom sqlfed@example.com -AlertTo dba@example.com -MailProfile DBA -Nodes SQLFED01,SQLFED02,SQLFED03

    # A node
    .\Install-SQLFed.ps1 -SqlInstance SQLFED03 -Role Node -FedMaster SQLFED01 -FedMasterSecondary SQLFED02 `
        -AlertFrom sqlfed@example.com -AlertTo dba@example.com -MailProfile DBA -Nodes SQLFED01,SQLFED02,SQLFED03

.NOTES
    SQLFed is a product of TTS LLC. https://www.sqlfed.com
    Free to use and modify; may not be resold. See LICENSE.md.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$SqlInstance = 'localhost',
    [pscredential]$SqlCredential,

    [Parameter(Mandatory)][ValidateSet('FedMaster', 'Node')][string]$Role,
    # SQL Server holding the FedMaster role, and an optional standby FedMaster.
    [Parameter(Mandatory)][string]$FedMaster,
    [string]$FedMasterSecondary,
    # Login the linked servers use to reach FedMaster. Omit to connect as the calling login (Windows auth).
    [pscredential]$LinkedServerCredential,

    [Parameter(Mandatory)][string]$AlertFrom,
    [Parameter(Mandatory)][string]$AlertTo,
    # Database Mail profile for alerts. Omit to leave pr_sendEmail as a stub you edit yourself.
    [string]$MailProfile,
    # All federated nodes, for SQLFed's own health checks (fn_returnSynchronizedNodes).
    [string[]]$Nodes,

    # This node is far from FedMaster and may receive large batches as bulk files.
    [switch]$SlowPipe,
    [string]$SecurityZone,
    # Download and apply changes, but never upload this node's own changes.
    [switch]$ReadOnly,

    [ValidateSet('SqlAgent', 'FreeAgent')][string]$JobAgent = 'SqlAgent',
    [string]$JobOwner = 'sa',
    # Start the Synchronize job straight away. By default it is created disabled.
    [switch]$EnableJob,

    [string]$DataPath,
    [string]$LogPath,
    # Drop and re-create the Synchronize database's objects if it already exists. Its data is lost.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Db = 'Synchronize'
function Write-Step($Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }

# ---------------------------------------------------------------- SQL helpers
$script:Connections = @{}
function Get-Connection([string]$Database = 'master') {
    if (-not $script:Connections[$Database]) {
        $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
        $b['Data Source'] = $SqlInstance; $b['Initial Catalog'] = $Database; $b['Application Name'] = 'SQLFed installer'
        if ($SqlCredential) { $b['User ID'] = $SqlCredential.UserName; $b['Password'] = $SqlCredential.GetNetworkCredential().Password }
        else { $b['Integrated Security'] = $true }
        $c = New-Object System.Data.SqlClient.SqlConnection $b.ConnectionString; $c.Open()
        $script:Connections[$Database] = $c
    }
    $script:Connections[$Database]
}
function Invoke-Sql([string]$Sql, [string]$Database = 'master', [hashtable]$Parameters = @{}, [switch]$Scalar) {
    $cmd = (Get-Connection $Database).CreateCommand(); $cmd.CommandText = $Sql; $cmd.CommandTimeout = 0
    foreach ($k in $Parameters.Keys) { [void]$cmd.Parameters.AddWithValue("@$k", $(if ($null -eq $Parameters[$k]) { [DBNull]::Value } else { $Parameters[$k] })) }
    if ($Scalar) { return $cmd.ExecuteScalar() }
    $t = New-Object System.Data.DataTable; $r = $cmd.ExecuteReader(); $t.Load($r); $r.Close(); , $t
}
function Get-Batches([string]$Path) {
    $text = [IO.File]::ReadAllText($Path) -replace "`r`n", "`n"
    $state = @{ ANSI_NULLS = 'ON'; QUOTED_IDENTIFIER = 'ON' }
    foreach ($b in [regex]::Split($text, '(?m)^[ \t]*GO[ \t]*(?:--[^\n]*)?$')) {
        if (-not $b.Trim()) { continue }
        $code = ($b -replace '(?s)/\*.*?\*/', '' -replace '--[^\n]*', '').Trim()
        if ($code -match '^(?i)SET\s+(ANSI_NULLS|QUOTED_IDENTIFIER)\s+(ON|OFF)\s*;?$') { $state[$Matches[1].ToUpper()] = $Matches[2].ToUpper(); continue }
        if ($code -match '^(?i)SET\s+ANSI_PADDING' -or -not $code) { continue }
        [pscustomobject]@{ File = $Path; Sql = $b; AnsiNulls = $state.ANSI_NULLS; QuotedId = $state.QUOTED_IDENTIFIER }
    }
}
function Invoke-Batch($Batch, [string]$Database) {
    $cmd = (Get-Connection $Database).CreateCommand(); $cmd.CommandTimeout = 0
    $cmd.CommandText = "SET ANSI_NULLS $($Batch.AnsiNulls); SET QUOTED_IDENTIFIER $($Batch.QuotedId);"; [void]$cmd.ExecuteNonQuery()
    $cmd.CommandText = $Batch.Sql; [void]$cmd.ExecuteNonQuery()
}
function Set-Setting([string]$Name, $Value) {
    Invoke-Sql -Database $Db -Parameters @{ n = $Name; v = "$Value" } @'
if exists (select 1 from dm_settings where settingName = @n) update dm_settings set settingValue = @v where settingName = @n
else insert into dm_settings (settingName, settingValue) values (@n, @v)
'@ | Out-Null
}
function Quote([string]$s) { "'" + ($s -replace "'", "''") + "'" }

# ---------------------------------------------------------------- 1. checks
Write-Step "Checking $SqlInstance"
$info = (Invoke-Sql @'
select cast(parsename(cast(serverproperty('ProductVersion') as nvarchar(128)), 4) as int) major, cast(serverproperty('EngineEdition') as int) engine,
       cast(serverproperty('Edition') as nvarchar(200)) edition, @@servername servername
'@).Rows[0]
Write-Host "SQL Server $($info.major) $($info.edition) ($($info.servername))"
if ($info.major -lt 9) { throw "SQL Server $($info.major) is not supported. SQLFed needs SQL Server 2005 (version 9) or later." }
if ($info.engine -eq 4 -and $JobAgent -ne 'FreeAgent') { throw "This is SQL Server Express, which has no SQL Server Agent. Install SQL Free Agent (https://www.sqlfreeagent.com) first, then re-run with -JobAgent FreeAgent." }
if ($JobAgent -eq 'SqlAgent') {
    # sys.dm_server_services exists from SQL Server 2008 R2 SP1; on older versions the check is skipped.
    $agent = Invoke-Sql "if object_id('sys.dm_server_services') is not null exec ('select status_desc from sys.dm_server_services where servicename like ''SQL Server Agent%''') else select cast(null as nvarchar(60)) as status_desc"
    if ($agent.Rows.Count -and $agent.Rows[0].status_desc -and $agent.Rows[0].status_desc -ne 'Running') { throw "SQL Server Agent is not running on $SqlInstance." }
} else {
    Write-Warning "Using SQL Free Agent. SQLFed creates its jobs with the standard msdb procedures, which SQL Free Agent runs; this pairing is still being validated, so test before production use."
}
if ($Role -eq 'FedMaster' -and ($info.servername -split '\\')[0] -ne ($FedMaster -split '\\')[0] -and $info.servername -ne $FedMaster) {
    Write-Warning "Installing with -Role FedMaster, but this server ($($info.servername)) is not the -FedMaster server ($FedMaster)."
}
$exists = Invoke-Sql "select count(*) from sys.databases where name = '$Db'" -Scalar
if ($exists -and -not $Force) { throw "A $Db database already exists on $SqlInstance. Use -Force to drop and re-create its objects (its data is lost)." }

# ---------------------------------------------------------------- 2. server options
Write-Step 'Setting server options'
if ($PSCmdlet.ShouldProcess($SqlInstance, 'Enable xp_cmdshell and remote access')) {
    Invoke-Sql "exec sp_configure 'show advanced options', 1; reconfigure; exec sp_configure 'xp_cmdshell', 1; exec sp_configure 'remote access', 1; reconfigure;" | Out-Null
}

# ---------------------------------------------------------------- 3. database and objects
Write-Step "Creating the $Db database"
if ($PSCmdlet.ShouldProcess($Db, 'Create database and objects')) {
    if (-not $exists) {
        $files = ''
        if ($DataPath -and $LogPath) {
            $files = " ON PRIMARY (NAME = N'$Db', FILENAME = N'$(Join-Path $DataPath "$Db.mdf")', SIZE = 256MB, FILEGROWTH = 256MB)" +
                     " LOG ON (NAME = N'${Db}_log', FILENAME = N'$(Join-Path $LogPath "${Db}_log.ldf")', SIZE = 256MB, FILEGROWTH = 256MB)"
        }
        Invoke-Sql "CREATE DATABASE [$Db]$files" | Out-Null
        foreach ($b in Get-Batches (Join-Path $RepoRoot "databases\$Db\database.sql")) {
            if ($b.Sql -notmatch '(?i)^\s*ALTER DATABASE') { continue }
            try { Invoke-Batch $b master } catch { Write-Verbose "Skipped option: $($b.Sql.Trim())" }
        }
        Invoke-Sql "ALTER DATABASE [$Db] SET RECOVERY SIMPLE" | Out-Null
    } else {
        Invoke-Sql -Database $Db @'
declare @s nvarchar(max)
set @s = N''
select @s = @s + N'drop trigger ' + quotename(schema_name(o.schema_id)) + '.' + quotename(o.name) + ';' from sys.objects o where o.type = 'TR' and o.parent_object_id <> 0
select @s = @s + N'drop ' + case type when 'P' then 'procedure' when 'V' then 'view' when 'U' then 'table' else 'function' end + ' ' + quotename(schema_name(schema_id)) + '.' + quotename(name) + ';'
    from sys.objects where type in ('P','V','FN','IF','TF','U') and is_ms_shipped = 0
exec (@s)
'@ | Out-Null
    }
    $queue = New-Object System.Collections.Generic.List[object]
    foreach ($kind in 'tables', 'functions', 'views', 'procedures', 'triggers') {
        $dir = Join-Path $RepoRoot "databases\$Db\$kind"
        if (Test-Path $dir) { foreach ($f in Get-ChildItem $dir -Filter *.sql | Sort-Object Name) { foreach ($b in Get-Batches $f.FullName) { $queue.Add($b) } } }
    }
    $pass = 0
    while ($queue.Count) {
        $pass++; $failed = New-Object System.Collections.Generic.List[object]; $errors = @{}
        foreach ($b in $queue) { try { Invoke-Batch $b $Db } catch { $failed.Add($b); $errors[$b] = $_.Exception.InnerException.Message } }
        Write-Host "Pass ${pass}: $($queue.Count - $failed.Count) succeeded, $($failed.Count) to retry"
        if ($failed.Count -eq $queue.Count) {
            foreach ($b in $failed) { Write-Warning "  $(Split-Path -Leaf $b.File): $($errors[$b])" }
            break
        }
        $queue = $failed
    }
}

# ---------------------------------------------------------------- 4. linked servers
Write-Step 'Creating FedMaster linked servers'
$provider = 'SQLOLEDB'
$providers = (Invoke-Sql 'exec master.dbo.xp_enum_oledb_providers').Rows | ForEach-Object { $_[0] }
foreach ($p in 'MSOLEDBSQL19', 'MSOLEDBSQL', 'SQLNCLI11') { if ($providers -contains $p) { $provider = $p; break } }
$targets = @{ 'FEDERATIONMASTER.PRO' = $FedMaster; 'FEDERATIONMASTER2.PRO' = $(if ($FedMasterSecondary) { $FedMasterSecondary } else { $FedMaster }) }
foreach ($ls in $targets.Keys) {
    if (-not $PSCmdlet.ShouldProcess($ls, "Linked server to $($targets[$ls]) via $provider")) { continue }
    $login = if ($LinkedServerCredential) {
        "exec sp_addlinkedsrvlogin @rmtsrvname = $(Quote $ls), @useself = 'false', @rmtuser = $(Quote $LinkedServerCredential.UserName), @rmtpassword = $(Quote $LinkedServerCredential.GetNetworkCredential().Password)"
    } else { "exec sp_addlinkedsrvlogin @rmtsrvname = $(Quote $ls), @useself = 'true'" }
    Invoke-Sql @"
if exists (select 1 from sys.servers where name = $(Quote $ls)) exec sp_dropserver $(Quote $ls), 'droplogins'
exec sp_addlinkedserver @server = $(Quote $ls), @srvproduct = N'', @provider = $(Quote $provider), @datasrc = $(Quote $targets[$ls])
exec sp_serveroption $(Quote $ls), 'rpc', 'true'
exec sp_serveroption $(Quote $ls), 'rpc out', 'true'
$login
"@ | Out-Null
    # 'remote proc transaction promotion' exists from SQL Server 2008; skip it on older versions.
    try { Invoke-Sql "exec sp_serveroption $(Quote $ls), 'remote proc transaction promotion', 'false'" | Out-Null } catch { Write-Verbose "Skipped remote proc transaction promotion on $ls" }
    Write-Host "  $ls -> $($targets[$ls])"
}
if (-not $FedMasterSecondary) { Write-Warning "No -FedMasterSecondary given: FEDERATIONMASTER2.PRO points at the primary FedMaster." }

# ---------------------------------------------------------------- 5. settings
Write-Step 'Writing settings'
if ($PSCmdlet.ShouldProcess("$Db.dbo.dm_settings", 'Write settings')) {
    $settings = [ordered]@{
        'Federation'                 = $(if ($Role -eq 'FedMaster') { 'Master' } else { 'Slave' })
        'FederationMasterServerName' = $FedMaster
        'FederationUse'              = 'Primary'
        'AlertFrom'                  = $AlertFrom
        'AlertTo'                    = $AlertTo
        'Is Slow Pipe'               = [int][bool]$SlowPipe
        'Command Threshold'          = 10000
        'Max Upload Minutes'         = 90
        'Verbose Logging'            = 0
        'TrimCommand'                = 12
        'TrimRemoteCommand'          = 12
    }
    if ($SecurityZone) { $settings['Security Zone'] = $SecurityZone }
    foreach ($k in $settings.Keys) { Set-Setting $k $settings[$k] }
    if ($ReadOnly) {
        Invoke-Sql -Database $Db "if not exists (select 1 from commandSynch) insert into commandSynch (isReadOnly) values (1) else update commandSynch set isReadOnly = 1" | Out-Null
    }
}

# ---------------------------------------------------------------- 6. email and node list
if ($MailProfile -and $PSCmdlet.ShouldProcess('pr_sendEmail', "Send through Database Mail profile $MailProfile")) {
    Invoke-Sql -Database $Db "if object_id('dbo.pr_sendEmail') is not null drop procedure dbo.pr_sendEmail" | Out-Null
    Invoke-Sql -Database $Db @"
CREATE procedure [dbo].[pr_sendEmail] (@cFrom varchar(500), @cTo varchar(500), @cSubject varchar(500), @cBody varchar(8000))
as
begin
	-- Generated by Install-SQLFed.ps1: sends SQLFed alerts through Database Mail
	exec msdb.dbo.sp_send_dbmail @profile_name = $(Quote $MailProfile), @from_address = @cFrom, @recipients = @cTo,
		@subject = @cSubject, @body = @cBody, @body_format = 'HTML'
end
"@ | Out-Null
}
if ($Nodes -and $PSCmdlet.ShouldProcess('fn_returnSynchronizedNodes', "Return $($Nodes.Count) nodes")) {
    $values = ($Nodes | ForEach-Object { "select $(Quote $_)" }) -join ' union all '
    Invoke-Sql -Database $Db "if object_id('dbo.fn_returnSynchronizedNodes') is not null drop function dbo.fn_returnSynchronizedNodes" | Out-Null
    Invoke-Sql -Database $Db @"
CREATE function [dbo].[fn_returnSynchronizedNodes](@cDataCenters varchar(500) = 'All')
RETURNS @nodes TABLE (ukey int identity, nodeName varchar(200))
as
begin
	-- Generated by Install-SQLFed.ps1. Re-run it with -Nodes, or edit this list, when nodes change.
	insert into @nodes (nodeName) $values
	return
end
"@ | Out-Null
}

# ---------------------------------------------------------------- 7. jobs
Write-Step 'Creating jobs'
foreach ($f in Get-ChildItem (Join-Path $RepoRoot 'jobs') -Filter *.sql | Sort-Object Name) {
    if (-not $PSCmdlet.ShouldProcess($f.BaseName, 'Create job')) { continue }
    Invoke-Sql -Database msdb -Parameters @{ n = $f.BaseName } "if exists (select 1 from msdb.dbo.sysjobs where name = @n) exec msdb.dbo.sp_delete_job @job_name = @n" | Out-Null
    foreach ($b in Get-Batches $f.FullName) {
        if ($b.Sql -match '(?i)^\s*USE\s+\[?msdb\]?\s*$') { continue }
        $b.Sql = $b.Sql -replace "@owner_login_name=N'sa'", "@owner_login_name=N'$($JobOwner -replace "'", "''")'"
        Invoke-Batch $b msdb
    }
    Write-Host "  $($f.BaseName)"
}
if ($EnableJob -and $PSCmdlet.ShouldProcess('SQLFed - Synchronize', 'Enable and start')) {
    Invoke-Sql "exec msdb.dbo.sp_update_job @job_name = N'SQLFed - Synchronize', @enabled = 1; exec msdb.dbo.sp_start_job @job_name = N'SQLFed - Synchronize'" | Out-Null
}

foreach ($c in $script:Connections.Values) { $c.Close() }
Write-Step 'Done'
Write-Host @"
SQLFed is installed on $SqlInstance as a $Role.

Next:
  - Install SQLFed on every other node, with the same -FedMaster and -FedMasterSecondary.
  - Federate tables with:  .\install\Add-FederatedTable.ps1 -SqlInstance <node> -Database <db> -Table <table>
    Run it on every node, starting from identical copies of the data.
  - $(if ($EnableJob) { 'The Synchronize job is running.' } else { "Enable the 'SQLFed - Synchronize' job on each node when the tables are ready." })
  - $(if ($MailProfile) { "Alerts go through Database Mail profile $MailProfile." } else { 'Edit Synchronize.dbo.pr_sendEmail so SQLFed can send you alerts.' })

Questions: https://github.com/TripleThreatSoftware/SQLFed/discussions
"@
