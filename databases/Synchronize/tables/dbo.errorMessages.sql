-- ================================================================================================
-- Synchronize.dbo.errorMessages
--
-- Errors raised by SQLFed's procedures (for example a failed file transfer or a trigger that could
-- not build its command). Review it alongside remoteCommandErrors.
-- ================================================================================================
/****** Object:  Table [dbo].[errorMessages] ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[errorMessages](
	[ukey] [int] IDENTITY(1,1) NOT NULL,
	[ymd] [datetime] NULL DEFAULT (getdate()),
	[ukey_website] [int] NULL,
	[errorSource] [varchar](200) NULL,
	[errorMessage] [varchar](max) NULL,
 CONSTRAINT [pk_errorMessages_ukey] PRIMARY KEY CLUSTERED ([ukey] ASC)
) ON [PRIMARY]
GO
