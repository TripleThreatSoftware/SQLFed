-- ================================================================================================
-- Synchronize.dbo.synchronizerLog
--
-- Logging from pr_synchronizeCommands. Detailed entries are written when the Verbose Logging
-- setting is on.
-- ================================================================================================
/****** Object:  Table [dbo].[synchronizerLog]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[synchronizerLog](
	[ukey] [int] IDENTITY(1,1) NOT NULL,
	[ymd] [datetime] NULL,
	[logMessage] [varchar](1000) NULL
) ON [PRIMARY]
GO
ALTER TABLE [dbo].[synchronizerLog] ADD  DEFAULT (getdate()) FOR [ymd]
GO
