-- ================================================================================================
-- Synchronize.dbo.remoteCommandErrors
--
-- Remote commands that failed to apply on this node. Each failure is recorded here and an alert is
-- sent; an operator may need to act. UKEY_LOCAL refers back to COMMANDS.UKEY on the originating
-- node.
-- ================================================================================================
/****** Object:  Table [dbo].[remoteCommandErrors]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[remoteCommandErrors](
	[ukey] [bigint] IDENTITY(1,1) NOT NULL,
	[ymd] [datetime] NULL,
	[serverName] [varchar](100) NULL,
	[ukey_local] [bigint] NULL,
	[databaseName] [varchar](100) NULL,
	[tableName] [varchar](100) NULL,
	[commandString] [varchar](max) NULL,
	[errorString] [varchar](max) NULL
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
/****** Object:  Index [ix_remoteCommandErrors_ymd]    Script Date: 11/6/2026 12:01:25 PM ******/
CREATE NONCLUSTERED INDEX [ix_remoteCommandErrors_ymd] ON [dbo].[remoteCommandErrors]
(
	[ymd] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, FILLFACTOR = 75, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
