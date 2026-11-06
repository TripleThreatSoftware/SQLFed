-- ================================================================================================
-- Synchronize.dbo.backupDatabaseLog
--
-- Record of database backups, used by SQLFed's log shipping helpers. Federated through its own
-- trigger.
-- ================================================================================================
/****** Object:  Table [dbo].[backupDatabaseLog]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[backupDatabaseLog](
	[Ukey] [bigint] IDENTITY(1,1) NOT FOR REPLICATION NOT NULL,
	[Ymd] [datetime] NULL,
	[Databasename] [varchar](100) NULL,
	[BackupPath] [varchar](4000) NULL,
	[isCompressed] [bit] NULL,
	[Backuptype] [varchar](10) NULL,
	[backupStartYMD] [datetime] NULL,
	[backupEndYMD] [datetime] NULL,
	[compressStartYMD] [datetime] NULL,
	[compressEndYMD] [datetime] NULL,
	[copyStartYMD] [datetime] NULL,
	[copyEndYMD] [datetime] NULL,
	[completedYMD] [datetime] NULL,
	[finishLSN] [varchar](150) NULL,
	[isMarkedforfull] [bit] NULL,
	[syncGUID] [uniqueidentifier] ROWGUIDCOL  NULL
) ON [PRIMARY]
GO
/****** Object:  Index [ix_backupDatabaseLog_ukey]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE CLUSTERED INDEX [ix_backupDatabaseLog_ukey] ON [dbo].[backupDatabaseLog]
(
	[Ukey] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 80, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
/****** Object:  Index [ix_backupDatabaseLog_syncGUID_ukey]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE NONCLUSTERED INDEX [ix_backupDatabaseLog_syncGUID_ukey] ON [dbo].[backupDatabaseLog]
(
	[syncGUID] ASC,
	[Ukey] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 80, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
ALTER TABLE [dbo].[backupDatabaseLog] ADD  DEFAULT (getdate()) FOR [Ymd]
GO
ALTER TABLE [dbo].[backupDatabaseLog] ADD  DEFAULT (newid()) FOR [syncGUID]
GO
ALTER TABLE [dbo].[backupDatabaseLog] ENABLE TRIGGER [trg_backupDatabaseLog_sync]
GO
