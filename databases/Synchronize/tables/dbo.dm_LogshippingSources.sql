-- ================================================================================================
-- Synchronize.dbo.dm_LogshippingSources
--
-- Log shipping helper: databases to ship from.
-- ================================================================================================
/****** Object:  Table [dbo].[dm_LogshippingSources]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[dm_LogshippingSources](
	[databaseName] [varchar](500) NOT NULL,
	[localbackupPath] [varchar](500) NULL,
	[logPathDestination] [varchar](500) NULL,
	[isCompressed] [bit] NULL,
	[isEncrypted] [bit] NULL,
	[encryptionPhrase] [varchar](500) NULL,
	[Daystokeep] [int] NULL,
	[listOfTaegetServers] [varchar](500) NULL,
	[lastbackupFilename] [varchar](500) NULL,
PRIMARY KEY CLUSTERED
(
	[databaseName] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
