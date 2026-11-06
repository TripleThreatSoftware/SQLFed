-- ================================================================================================
-- Synchronize.dbo.dm_LogshippingTargets
--
-- Log shipping helper: where shipped logs are restored.
-- ================================================================================================
/****** Object:  Table [dbo].[dm_LogshippingTargets]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[dm_LogshippingTargets](
	[databaseName] [varchar](500) NULL,
	[logPathSource] [varchar](500) NULL,
	[localLogPath] [varchar](500) NULL,
	[isCompressed] [bit] NULL,
	[isEncrypted] [bit] NULL,
	[EncryptionPhrase] [varchar](500) NULL,
	[SourceServerName] [varchar](500) NULL,
	[lastFileloaded] [varchar](500) NULL,
	[daysToKeeplocally] [int] NULL,
	[standbyFilePathName] [varchar](500) NULL,
	[moveCompressedToLocal] [bit] NULL,
	[ProcessFileNumberLimit] [int] NULL,
	[KillSpidsFromTime] [int] NULL,
	[KillSpidsToTime] [int] NULL
) ON [PRIMARY]
GO
