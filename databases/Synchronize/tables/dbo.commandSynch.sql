-- ================================================================================================
-- Synchronize.dbo.commandSynch
--
-- Where this node is up to. LastDownloadedCommand / LastDownload: the last REMOTECOMMANDS row
-- downloaded from FedMaster and when it was checked. LastUploadedCommand / LastUpload: the last
-- local COMMANDS row uploaded to FedMaster and when. LastMasterDownloadedCommand /
-- LastMasterDownload: the last FedMaster COMMANDS row downloaded and when. isReadOnly: this node
-- downloads and applies changes but never uploads its own.
-- ================================================================================================
/****** Object:  Table [dbo].[commandSynch]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[commandSynch](
	[ukey] [int] IDENTITY(1,1) NOT NULL,
	[lastDownloadedCommand] [bigint] NULL,
	[lastDownload] [datetime] NULL,
	[lastUploadedCommand] [bigint] NULL,
	[lastUpload] [datetime] NULL,
	[lastMasterDownloadedCommand] [bigint] NULL,
	[lastMasterDownload] [datetime] NULL,
	[isReadOnly] [bit] NULL
) ON [PRIMARY]
GO
