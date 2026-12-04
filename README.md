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
  30 minutes old, which could overwrite newer ones.
- **Gap and fault detection:** missing command keys, connection faults, FedMaster role changes and
  loops are detected and alerted on, with retries.
- **Slow links:** nodes far from FedMaster can receive large backlogs as bulk (BCP) files.
- **Monitoring:** `pr_monitorSynchPerformance` and `pr_monitorSynchronizer` alert on slow apply times,
  stale nodes and unreachable nodes.

## Things to know

- **Column types:** SQLFed replicates `varchar`, `nvarchar`, `uniqueidentifier`, `int`, `bigint`, `bit`,
  `decimal` and `datetime` (to the second) columns. Columns of other types aren't replicated yet.
- **No interface:** SQLFed is entirely T-SQL. You operate it by watching its jobs and querying its tables:
  `commandSynch` (progress), `remoteCommands` (anything with `isAppliedLocally = 0` is waiting),
  `remoteCommandErrors` (changes that didn't apply), `errorMessages` and `synchronizerLog`.
- **Redundancy:** every node holds the full data. FedMaster has a standby, reached through the second
  linked server; changing `FederationUse` on FedMaster moves every node to it.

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

On every node, FedMaster first, from an elevated PowerShell prompt:

```powershell
.\install\Install-SQLFed.ps1 -SqlInstance SQLFED01 -Role FedMaster -FedMaster SQLFED01 -FedMasterSecondary SQLFED02 `
    -AlertFrom sqlfed@example.com -AlertTo dba@example.com -MailProfile DBA -Nodes SQLFED01,SQLFED02,SQLFED03
.\install\Install-SQLFed.ps1 -SqlInstance SQLFED02 -Role Node -FedMaster SQLFED01 -FedMasterSecondary SQLFED02 `
    -AlertFrom sqlfed@example.com -AlertTo dba@example.com -MailProfile DBA -Nodes SQLFED01,SQLFED02,SQLFED03
```

Then federate each table, on FedMaster first, then copy the table to the other nodes and run it there:

```powershell
.\install\Add-FederatedTable.ps1 -SqlInstance SQLFED01 -Database Orders -Table orderHeader
```

Finally, enable the **SQLFed - Synchronize** job on each node. `Get-Help <script> -Full` lists every option;
add `-WhatIf` to see what a script would do.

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
