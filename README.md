# SQLFed

Horizontal federation for Microsoft SQL Server. Every node reads and writes the same data, and changes
reach every other node in near real time, across servers and datacenters. Built entirely in T-SQL:
one database, one trigger per federated table, and one job per node.
A product of TTS LLC. https://www.sqlfed.com

Also known as Synchronizer, after the `Synchronize` database it lives in.

> **Status:** the code has run in production for more than a decade. The installer and table helper in `install/` are new and not yet tested end to end.

## How it works

SQLFed uses a hub and spoke ("star") model. One node holds the **FedMaster** role; every change between
nodes passes through it. FedMaster is otherwise an ordinary node, and any node can take the role.

1. A change to a federated table fires the table's trigger, which calls `pr_sync_trigger`.
2. `pr_sync_trigger` builds the INSERT, UPDATE or DELETE that reproduces the change and writes it to the
   local `COMMANDS` table.
3. On every node, the always-running **SQLFed - Synchronize** job (`pr_synchronizeCommands`) uploads new
   `COMMANDS` to FedMaster and downloads everyone else's changes into its `REMOTECOMMANDS` table, then
   applies them locally in FedMaster's time order.
4. FedMaster applies the changes it receives too, so every node ends up with every change applied
   and logged.

Rows are matched across nodes by a `syncGUID` column. All writes are full-row writes, so the federation
converges. Nodes reach FedMaster through two linked servers, `FEDERATIONMASTER.PRO` and
`FEDERATIONMASTER2.PRO` (the standby FedMaster); the FedMaster role can fail over gracefully between them.

Where identity values must be unique and sequential across nodes, FedMaster generates them centrally.
`examples/` shows the pattern: nodes claim pre-created "ready records", and ask FedMaster only when
they run out.

### Safety features

- **Command Threshold:** the job stops itself if a node produces more than 10,000 local commands at once,
  on the assumption that's a mistake.
- **Max Upload Minutes:** a node that has been offline stops rather than upload changes more than
  90 minutes old (the default), which could overwrite newer ones. Raise it for nodes that work offline longer.
- **Gap and fault detection:** missing command keys, connection faults, FedMaster role changes and
  loops are detected and alerted on, with retries.
- **Slow links:** nodes far from FedMaster can receive large backlogs as bulk (BCP) files.
- **Monitoring:** `pr_monitorSynchPerformance` and `pr_monitorSynchronizer` alert on slow apply times,
  stale nodes and unreachable nodes.

## Supported column types

| Column type | Replicates | Notes |
|---|---|---|
| `varchar` | Yes | Any length, including `max`. Apostrophes are removed from values. |
| `nvarchar` | Yes | Any length, including `max`. Apostrophes are removed. Command text is stored as `varchar`, so characters outside the database's code page arrive as `?` (full Unicode is on the [roadmap](ROADMAP.md)). |
| `uniqueidentifier` | Yes | Includes the required `syncGUID` column. |
| `int` | Yes | An IDENTITY column should be named `ukey`. |
| `bigint` | Yes | |
| `bit` | Yes | |
| `decimal` | Yes | Up to 20 characters as written, sign and decimal point included. |
| `datetime` | Yes | To the second; milliseconds are dropped. |
| Anything else | No | `char`, `nchar`, `tinyint`, `smallint`, `numeric`, `money`, `float`, `real`, `date`, `time`, `datetime2`, `smalldatetime`, `datetimeoffset`, `text`, `ntext`, binary types, `xml`, spatial types, `sql_variant`, user-defined types. |

A column that isn't replicated is left out of the generated statements. On an INSERT, other nodes get
the column's default or NULL; on an UPDATE, they keep the value they had. If the column is NOT NULL
with no default, the INSERT fails on other nodes and is logged in `remoteCommandErrors`. The usual fix is
a type change before federating (`char` to `varchar`, `smallint` to `int`, `money` to `decimal`,
`datetime2` to `datetime`, `text` to `varchar(max)`).

To list the columns in a database that won't replicate:

```sql
select t.name as tableName, c.name as columnName, ty.name as columnType
from sys.columns c
join sys.tables t on t.object_id = c.object_id
join sys.types ty on ty.user_type_id = c.user_type_id
where ty.name not in ('varchar', 'nvarchar', 'uniqueidentifier', 'int', 'bigint', 'bit', 'decimal', 'datetime')
order by t.name, c.column_id
```

## Things to know

- **Column types:** eight types replicate; see [Supported column types](#supported-column-types).
- **No interface:** SQLFed is entirely T-SQL. You operate it by watching its jobs and querying its tables:
  `commandSynch` (progress), `remoteCommands` (anything with `isAppliedLocally = 0` is waiting),
  `remoteCommandErrors` (changes that didn't apply), `errorMessages` and `synchronizerLog`.
- **Redundancy:** every node holds the full data. FedMaster has a standby, reached through the second
  linked server; changing `FederationUse` on FedMaster moves every node to it.

## Adding a node

1. Take a full backup of the federated database from any existing node (FedMaster or another node).
2. Restore it on the new server. The restore is recorded in the new node's `msdb.dbo.backupset`, and that
   backup date is where catch-up starts; restoring log backups on top moves it forward.
3. Run the installer on the new node, pointing it at the primary and standby FedMaster.
4. Start the Synchronize job. On its first run it sees that nothing has been applied locally, reads the
   backup date, downloads what FedMaster holds, and applies every change made after that date, in order.
   It also applies changes made on other nodes before the backup that reached FedMaster after it, so none
   fall through the gap.

FedMaster keeps changes for `TrimRemoteCommand` hours (12 by default). Start the new node within that
window of the backup, or raise the setting on FedMaster first.

## The protocol

[PROTOCOL.md](PROTOCOL.md) documents the contract every node keeps: row identity, the command format,
how nodes push, pull and apply, ordering, identity issuance, settings, and what a SQLFed-compatible
endpoint on another database engine would need to do.

## Layout

| Path | What it holds |
|---|---|
| `databases/Synchronize/` | The Synchronize database: `database.sql`, then one file per table, function, procedure and trigger |
| `jobs/` | **SQLFed - Synchronize** (always running) and the hourly trim jobs |
| `templates/` | The trigger every federated table gets |
| `examples/` | Central identity generation with ready records, from a production deployment |
| `install/` | `Install-SQLFed.ps1` (per node) and `Add-FederatedTable.ps1` (per table, per node) |

## Installing

**Supported versions:** SQL Server 2005 and later, on any edition. The scripts avoid newer syntax so they
install on older and out-of-support versions; production deployments have run SQL Server 2014 and 2019.
Nodes in one federation can mix versions and editions.

- **SQL Server Web, Standard or Enterprise edition:** jobs run on SQL Server Agent.
- **SQL Server Express:** Express has no SQL Server Agent. Install [SQL Free Agent](https://www.sqlfreeagent.com)
  first, then run the installer with `-JobAgent FreeAgent`. SQLFed creates its jobs with the standard msdb
  procedures, which SQL Free Agent runs. This pairing is still being validated, so test before production use.

Most federations start from one working server. From an elevated PowerShell prompt:

1. **Make your running server FedMaster.**

   ```powershell
   .\install\Install-SQLFed.ps1 -SqlInstance SQLFED01 -Role FedMaster -FedMaster SQLFED01 -FedMasterSecondary SQLFED02 `
       -AlertFrom sqlfed@example.com -AlertTo dba@example.com -MailProfile DBA -Nodes SQLFED01,SQLFED02,SQLFED03
   ```

2. **Federate its tables** (adds `syncGUID` where needed, and the SQLFed trigger). To do every table in a database:

   ```powershell
   $tables = Invoke-Sqlcmd -ServerInstance SQLFED01 -Database Orders -Query "select name from sys.tables where is_ms_shipped = 0"
   foreach ($t in $tables) { .\install\Add-FederatedTable.ps1 -SqlInstance SQLFED01 -Database Orders -Table $t.name }
   ```

3. **Enable the SQLFed - Synchronize job on FedMaster.** Changes are now captured.
4. **Build each new node:** install SQLFed on an empty server with `-Role Node`, then back up FedMaster's
   federated databases and restore them on the node under the same names. Triggers and `syncGUID` values come
   with the restore.
5. **Enable the node's Synchronize job.** It catches up from the backup date (see [Adding a node](#adding-a-node)).
   Repeat for the standby and every other node.

To add a table to a running federation later, run `Add-FederatedTable.ps1` on FedMaster first, copy the table
(with its `syncGUID` values) to each node, then run the script on each node to add the trigger.
`Get-Help <script> -Full` lists every option; add `-WhatIf` to see what a script would do.

### Requirements and limits

- A job agent on every node: SQL Server Agent, or SQL Free Agent on Express.
- Network access from every node to FedMaster and the standby, for the linked servers.
- `xp_cmdshell` enabled, for bulk transfers to slow-link nodes.
- Federated tables need a `syncGUID` column. If a federated table has an IDENTITY column, name it `ukey`:
  SQLFed's update statements skip a column of that name.
- SQLFed removes apostrophes from values it replicates, as a guard against SQL injection
  (see ROADMAP.md).
- `pr_sendEmail` ships as a stub. Pass `-MailProfile` to have the installer point it at Database Mail.

## License

Free to use and modify, for any purpose, under the Apache License 2.0 with the Commons Clause
condition: you may not sell SQLFed, or a product or service (including hosting or paid support) whose value
derives substantially from it. See [LICENSE.md](LICENSE.md).

## Help

Questions go in [Discussions](https://github.com/TripleThreatSoftware/SQLFed/discussions). Paid support from TTS is at
[support.triplethreatsoftware.com](https://support.triplethreatsoftware.com/); see [SUPPORT.md](SUPPORT.md).
