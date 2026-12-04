# Roadmap

Improvements under consideration for SQLFed's core, roughly in priority order.
Contributions toward any of them are welcome; open a Discussion first for the larger ones.

## High priority

- **Parameterized SQL.** Replicated statements are applied as ad hoc SQL, which fills the ad hoc plan cache
  on busy nodes. Converting them to parameterized statements would let SQL Server reuse plans.
- **Queues by table.** All changes apply in one serial, time-ordered stream. Letting chosen tables' changes
  jump the line would help time-sensitive data when other tables are busy.
- **Separate upload and download.** Uploading and downloading run one after the other in a single loop, so a
  large upload holds up downloads and vice versa. Running them independently removes that wait.
- **Local FedMaster per datacenter.** Changes that need a round trip through a distant FedMaster pay the
  transit time in each direction. Distributing the FedMaster role would let each datacenter have a nearby one.

## Medium priority

- **Large local batches.** Remote nodes on slow links already receive large backlogs as bulk files. A similar
  path from local nodes to FedMaster would make batches of more than 10,000 changes more fault-tolerant.
- **Apostrophes in data.** SQLFed currently strips apostrophes from replicated values as an injection guard.
  Handling them safely would let them replicate unchanged.
- **Full Unicode for `nvarchar`.** Command text is stored as `varchar` and values pass through
  `fn_sqlSafe(varchar(max))` without `N'...'` literals, so `nvarchar` characters outside the database's
  code page arrive as `?`. Storing commands as `nvarchar(max)` and writing `N'...'` literals would carry
  every character through unchanged. Parameterized SQL (above) would solve it as well.
- **Automated FedMaster failover.** Failover is built in but started by an operator. A witness could start it
  automatically.

## Low priority

- **Graduated alerting.** `pr_monitorSynchPerformance` alerts when apply times stay above 90 seconds.
  Intermediate thresholds would give earlier warning.
- **More metrics.** Capture loop timings and signs of implementation problems (indexing, blocking, very
  chatty tables), with reporting procedures and alerts around them.
