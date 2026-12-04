# The SQLFed protocol

How SQLFed nodes capture, exchange and apply changes. This is the contract any node must keep,
whether it's a SQL Server running SQLFed's own T-SQL or, in future, a **SQLFed-compatible endpoint**
on another database engine.

This document describes protocol version 1, **as implemented** in this repository. Where the code
and this document disagree, the code wins; please open an issue.

## Terms

| Term | Meaning |
|---|---|
| **Node** | A database server taking part in the federation. Every node holds the federated data. |
| **FedMaster** | The node that relays every change and sets the global order. It is also an ordinary node. |
| **Standby FedMaster** | A second node ready to take the FedMaster role. |
| **Federated table** | A table whose changes are captured and replicated. Other tables stay local. |
| **Command** | One captured change, stored as a single INSERT, UPDATE or DELETE statement. |
| **Endpoint** | Anything that performs a node's duties (capture, push, pull, apply). |

## 1. Row identity

- Every federated table has a column named **`syncGUID`** (`uniqueidentifier`, default `NEWID()`).
  It identifies a row identically on every node. UPDATE and DELETE commands find rows by it, so it
  should be indexed.
- A table's IDENTITY column, if any, must be named **`ukey`**.
- Where a table's identity values must match on every node, the table is federated with
  `IdentityInsert = 1`: INSERT commands then carry the `ukey` value and wrap the insert in
  `SET IDENTITY_INSERT ... ON/OFF`.
- New identity values that must be unique across the federation are issued by FedMaster (section 8).

## 2. Capture

- Each federated table has one trigger, `trg_<table>_sync`, for INSERT, UPDATE and DELETE
  (`templates/trg_TABLENAME_sync.sql`). It copies `inserted` and `deleted` to temp tables and calls
  `Synchronize.dbo.pr_sync_trigger @database, @table, @identityInsert`.
- `pr_sync_trigger` writes one command per affected row to the local **`COMMANDS`** table:
  - a row in `inserted` and `deleted` (matched on `ukey`): **UPDATE**
  - a row only in `inserted`: **INSERT**
  - a row only in `deleted`: **DELETE**
- Tables without a `syncGUID` column are ignored.
- **Echo suppression.** While a node applies a remote command it sets `CONTEXT_INFO` to `0x01`,
  and `pr_sync_trigger` returns immediately when it sees that value, so applied changes are never
  captured again. An endpoint must suppress echoes in an equivalent way.

## 3. The command

### Local queue: `COMMANDS`

| Column | Type | Meaning |
|---|---|---|
| `ukey` | bigint identity | Local sequence number; strictly increasing |
| `ymd` | datetime | When the change was captured (local clock) |
| `databaseName` | varchar(100) | Database of the federated table |
| `tableName` | varchar(100) | Federated table |
| `commandString` | varchar(max) | The statement that reproduces the change |

### Federation log: `REMOTECOMMANDS`

Held on FedMaster (the authoritative log) and mirrored on every node.

| Column | Type | Meaning |
|---|---|---|
| `ukey` | bigint identity | Position in FedMaster's log |
| `ymd` | datetime | Capture time, adjusted to FedMaster's clock (section 4) |
| `serverName` | varchar(100) | Originating node (`@@SERVERNAME`) |
| `ukey_local` | bigint | The command's `COMMANDS.ukey` on the originating node |
| `databaseName`, `tableName`, `commandString` | | As in `COMMANDS` |
| `isAppliedLocally` | bit | Set once this node has processed the command |
| `rowsAffected` | int | Rows affected when applied; `-99` when applying failed |
| `appliedDate` | datetime | When this node processed it |

`(serverName, ukey_local)` uniquely identifies a command across the federation.

### Statement forms

```sql
-- INSERT (identity_insert lines only when the table is federated with IdentityInsert = 1)
set identity_insert Db.dbo.Customers on
insert into Db.dbo.Customers ([ukey], [name], [email], [created], [syncGUID])
  values (1042, 'Ada Smith', 'ada@example.com', '2026-12-04 09:15:00', '9b2c...-...')
set identity_insert Db.dbo.Customers off

-- UPDATE: every replicated column except ukey and syncGUID (a full-row write)
update Db.dbo.Customers set [name] = 'Ada Smith', [email] = 'ada@example.org',
  [created] = '2026-12-04 09:15:00' where syncGUID = '9b2c...-...'

-- DELETE
delete from Db.dbo.Customers where syncGUID = '9b2c...-...'
```

Names are always `<database>.dbo.<table>`; columns are bracketed.

### Value encoding (version 1)

| Column types | Encoded as |
|---|---|
| `varchar`, `nvarchar`, `uniqueidentifier` | Quoted string; **apostrophes are removed** (`fn_sqlSafe`). Command text is `varchar`, so `nvarchar` characters outside the code page become `?` |
| `int`, `bigint`, `bit`, `decimal` | Unquoted, via `CONVERT(varchar(20), ...)` (so at most 20 characters) |
| `datetime` | Quoted, style 120: `'yyyy-mm-dd hh:mi:ss'` (whole seconds) |
| Any value that is NULL | `null` |
| Any other type | **Not replicated** in version 1 |

Because UPDATEs carry every replicated column, applying the same commands in the same order
always yields the same row.

## 4. Push

On every loop of the **SQLFed - Synchronize** job, each node:

1. Finds the last command FedMaster already holds from it:
   `max(ukey_local)` in FedMaster's `REMOTECOMMANDS` where `serverName = @@SERVERNAME`.
2. Measures its clock offset from FedMaster (`FedMaster getDate() - local getDate()`, in ms).
3. Inserts its newer `COMMANDS` rows into FedMaster's `REMOTECOMMANDS`, as
   `(ymd + offset, @@SERVERNAME, ukey, databaseName, tableName, commandString)`, in `ukey` order.

Guards before pushing:

- **Command Threshold** (default 10,000): if the node has produced more new commands than this at
  once, it stops itself, on the assumption they're a mistake.
- **Max Upload Minutes**: if the commands waiting to be pushed span more minutes than this (and there
  are more than 10), the node stops rather than let old changes overwrite newer ones. The default
  is 90; raise it for nodes expected to work offline for long periods.
- **Gap detection**: if the expected run of `ukey` values isn't all present, the node waits briefly,
  then alerts.

## 5. Pull

Each node then:

1. Downloads FedMaster's `REMOTECOMMANDS` rows with
   `ukey > lastDownloadedCommand and ukey <= max(ukey where ymd <= now)`
   (`pr_returnRemoteCommands`), and FedMaster's own local `COMMANDS` since
   `lastMasterDownloadedCommand` (`pr_returnCommands`). Progress is kept in `commandSynch`.
2. Skips rows it already has (matched on `serverName` and `ukey_local`) and adds the rest to its
   own `REMOTECOMMANDS`.

**Bulk path.** A node with **Is Slow Pipe** set, whose backlog exceeds the Command Threshold, asks
FedMaster to export the range with `bcp` (`pr_returnRemoteCommands_bulk`, `pr_returnCommands_bulk`)
and send the file with UFTP (`pr_sendFile_uftp`, up to five retries). The node bulk-loads the file
into a staging table and continues as above.

## 6. Apply

- Pending commands are those with `isAppliedLocally = 0` and `serverName <> @@SERVERNAME`
  (a node never re-applies its own changes).
- They are applied **one at a time**, in the order **`ymd, serverName, ukey_local`**, with echo
  suppression on (section 2).
- After each command: `isAppliedLocally = 1`, `rowsAffected`, `appliedDate`.
- An UPDATE that affects 0 rows, or any command that affects more than 1 row, is recorded in
  `remoteCommandErrors` and processing continues.
- A command that fails is recorded in `remoteCommandErrors` and marked applied with
  `rowsAffected = -99`, so it isn't fetched again. Repeated failures raise an alert.
- Nodes restored from a backup apply only commands newer than the backup.

## 7. Ordering and convergence

- FedMaster's log is the single source of order. Capture times are normalized to FedMaster's clock
  at push time, and every node applies in the same `ymd, serverName, ukey_local` order.
- Commands are full-row writes keyed by `syncGUID`, so nodes converge.
- Replication is asynchronous: a node commits locally first, and other nodes receive the change on
  their next loop (about 300 ms inside a datacenter).
- Each change is applied singly, even within a large batch. That keeps every node identical, at the
  cost of queueing behind very large batches.

## 8. Identity issuance (ready records)

For tables whose new identity values must be unique across the federation
(`examples/pr_federate_users_create.sql`, `examples/pr_maintainReadyRecords.sql`):

1. FedMaster pre-creates placeholder rows for each node, sized from that node's inserts in the last
   hour (at least 100). They replicate like any other change, carrying FedMaster-issued identities.
2. A node claims one of its own placeholders (under an exclusive `sp_getapplock`), and fills in the
   real values with an UPDATE that replicates normally.
3. If none are left, the node asks FedMaster to create the row through the linked server, and waits
   for it to arrive.

Cache size is up to you; a large cache costs nothing and lets a node work offline longer.

## 9. Roles, settings and failover

Settings live in `Synchronize.dbo.dm_settings` as name/value pairs:

| Setting | Meaning |
|---|---|
| `Federation` | This node's role: `Master` or `Slave` |
| `FederationMasterServerName` | Server currently holding the FedMaster role |
| `FederationUse` | `Primary` or `Secondary`: which FedMaster every node talks to |
| `Command Threshold` | See section 4 (default 10,000) |
| `Max Upload Minutes` | See section 4 (default 90) |
| `Is Slow Pipe` | This node may receive backlogs as bulk files |
| `Security Zone` | The zone this node operates in, such as US or EU |
| `TrimCommand`, `TrimRemoteCommand` | Hours of history to keep (default 12) |
| `Verbose Logging`, `AlertFrom`, `AlertTo` | Logging and alert addresses |

Nodes reach FedMaster through two linked servers, `FEDERATIONMASTER.PRO` (primary) and
`FEDERATIONMASTER2.PRO` (standby). Changing `FederationUse` on FedMaster moves every node to the
other one gracefully.

## 10. Implementing a SQLFed-compatible endpoint

An endpoint on another engine must:

1. **Identify rows** by a `syncGUID` stored with every shared row.
2. **Capture** inserts, updates and deletes to shared tables as commands in the section 3 forms, with
   a strictly increasing local sequence number, and never re-capture changes it applied (echo
   suppression).
3. **Push** commands to FedMaster's `REMOTECOMMANDS` in sequence order, with `serverName`,
   `ukey_local` and a capture time adjusted to FedMaster's clock (section 4).
4. **Pull** new `REMOTECOMMANDS` rows (and FedMaster's own `COMMANDS`) by key range, keeping its
   own progress.
5. **Apply** them one at a time in `ymd, serverName, ukey_local` order, translating each statement
   into its own dialect, and record the outcome.

The simplest endpoint is **receive-only**: it performs only steps 1, 4 and 5, for example a
PostgreSQL reporting copy fed from SQL Server. Translation then means mapping
`<db>.dbo.<table>` names, dropping or replacing `SET IDENTITY_INSERT`, and parsing the value forms
in section 3.

## 11. Known limitations of version 1

- Only the column types listed in section 3 are replicated.
- Apostrophes are removed from string values. Parameterized statements are on the
  [roadmap](ROADMAP.md).
- `datetime` values carry whole seconds; `decimal` values are limited to 20 characters.
- Tables are assumed to be in the `dbo` schema.
- Commands are T-SQL; other engines need translation.
