-- ================================================================================================
-- Synchronize.dbo.remoteCommands
--
-- Every change made to federated tables on other nodes. The Synchronize job downloads these rows
-- from FedMaster and runs each COMMANDSTRING locally in time order, then sets isAppliedLocally,
-- appliedDate and rowsAffected. UKEY_LOCAL refers back to COMMANDS.UKEY on the node where the
-- change was made.
-- ================================================================================================
/****** Object:  Table [dbo].[remoteCommands]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[remoteCommands](
	[ukey] [bigint] IDENTITY(1,1) NOT NULL,
	[ymd] [datetime] NULL,
	[serverName] [varchar](100) NULL,
	[ukey_local] [bigint] NULL,
	[databaseName] [varchar](100) NULL,
	[tableName] [varchar](100) NULL,
	[commandString] [varchar](max) NULL,
	[isAppliedLocally] [bit] NULL,
	[rowsAffected] [int] NULL,
	[appliedDate] [datetime] NULL
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
/****** Object:  Index [ix_remoteCommands_ukey]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE CLUSTERED INDEX [ix_remoteCommands_ukey] ON [dbo].[remoteCommands]
(
	[ukey] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 80, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
SET ANSI_PADDING ON
GO
/****** Object:  Index [ix_remoteCommands_servername_isappliedlocally_databasename_inc_tablename_commandstring_ymd_local_ukey]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE NONCLUSTERED INDEX [ix_remoteCommands_servername_isappliedlocally_databasename_inc_tablename_commandstring_ymd_local_ukey] ON [dbo].[remoteCommands]
(
	[serverName] ASC,
	[isAppliedLocally] ASC,
	[databaseName] ASC
)
INCLUDE([tableName],[commandString],[ukey],[ymd],[ukey_local]) WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 60, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
SET ANSI_PADDING ON
GO
/****** Object:  Index [ix_remoteCommands_servername_ukeylocal]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE NONCLUSTERED INDEX [ix_remoteCommands_servername_ukeylocal] ON [dbo].[remoteCommands]
(
	[serverName] ASC,
	[ukey_local] ASC,
	[ukey] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 80, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
/****** Object:  Index [ix_remoteCommands_ymd_inc_isAppliedLocally_appliedDate]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE NONCLUSTERED INDEX [ix_remoteCommands_ymd_inc_isAppliedLocally_appliedDate] ON [dbo].[remoteCommands]
(
	[ymd] ASC
)
INCLUDE([isAppliedLocally],[appliedDate]) WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 75, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
ALTER TABLE [dbo].[remoteCommands] ADD  DEFAULT ((0)) FOR [isAppliedLocally]
GO
