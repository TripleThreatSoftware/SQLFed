-- ================================================================================================
-- Synchronize.dbo.commands
--
-- Every change made on this node to a federated table. The table's trigger calls pr_sync_trigger,
-- which reads INSERTED and DELETED and writes the equivalent INSERT, UPDATE or DELETE statement to
-- COMMANDSTRING here, ready to upload to FedMaster.
-- ================================================================================================
/****** Object:  Table [dbo].[commands]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[commands](
	[ukey] [bigint] IDENTITY(1,1) NOT NULL,
	[ymd] [datetime] NULL,
	[databaseName] [varchar](100) NULL,
	[tableName] [varchar](100) NULL,
	[commandString] [varchar](max) NULL
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
/****** Object:  Index [ix_commands_ukey]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE CLUSTERED INDEX [ix_commands_ukey] ON [dbo].[commands]
(
	[ukey] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 60, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
/****** Object:  Index [ix_commands_ymd]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE NONCLUSTERED INDEX [ix_commands_ymd] ON [dbo].[commands]
(
	[ymd] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 75, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
ALTER TABLE [dbo].[commands] ADD  DEFAULT (getdate()) FOR [ymd]
GO
